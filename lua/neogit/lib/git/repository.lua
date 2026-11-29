local a = require("neogit.lib.async")
local logger = require("neogit.logger")
local Path = require("neogit.lib.path")
local git = require("neogit.lib.git")
local ItemFilter = require("neogit.lib.item_filter")
local util = require("neogit.lib.util")

local modules = {
  "status",
  "branch",
  "stash",
  "log",
  "rebase",
  "sequencer",
  "merge",
  "bisect",
  "tag",
  "hooks",
}

---@class NeogitRepoState
---@field git_path          fun(self, ...): NeogitPath
---@field worktree_git_path fun(self, ...): NeogitPath
---@field refresh           fun(self, table)
---@field worktree_root     string Absolute path to the root of the current worktree
---@field worktree_git_dir  string Absolute path to the .git/ dir of the current worktree
---@field git_dir           string Absolute path of the .git/ dir for the repository
---@field head              NeogitRepoHead
---@field upstream          NeogitRepoRemote
---@field pushRemote        NeogitRepoRemote
---@field untracked         NeogitRepoIndex
---@field unstaged          NeogitRepoIndex
---@field staged            NeogitRepoIndex
---@field stashes           NeogitRepoStash
---@field recent            NeogitRepoRecent
---@field sequencer         NeogitRepoSequencer
---@field rebase            NeogitRepoRebase
---@field merge             NeogitRepoMerge
---@field bisect            NeogitRepoBisect
---@field hooks             string[]
---
---@class NeogitRepoHead
---@field branch         string|nil
---@field oid            string|nil
---@field abbrev         string|nil
---@field detached       boolean
---@field commit_message string|nil
---@field tag            NeogitRepoHeadTag
---
---@class NeogitRepoHeadTag
---@field name           string|nil
---@field oid            string|nil
---@field distance       number|nil
---
---@class NeogitRepoRemote
---@field branch         string|nil
---@field commit_message string|nil
---@field remote         string|nil
---@field ref            string|nil
---@field abbrev         string|nil
---@field oid            string|nil
---@field unmerged       NeogitRepoIndex
---@field unpulled       NeogitRepoIndex
---
---@class NeogitRepoIndex
---@field items          StatusItem[]
---
---@class NeogitRepoStash
---@field items          StashItem[]
---
---@class NeogitRepoRecent
---@field items          table[] CommitItems interleaved with Connector Rows ({ graph = ... } decoration entries)
---
---@class NeogitRepoSequencer
---@field items          SequencerItem[]
---@field head           string|nil
---@field head_oid       string|nil
---@field revert         boolean
---@field cherry_pick    boolean
---
---@class NeogitRepoRebase
---@field items          RebaseItem[]
---@field onto           RebaseOnto
---@field head           string|nil
---@field head_oid       string|nil
---@field current        string|nil
---
---@class NeogitRepoMerge
---@field items          MergeItem[]
---@field head           string|nil
---@field msg            string
---@field branch         string|nil
---
---@class NeogitRepoBisect
---@field items          BisectItem[]
---@field finished       boolean
---@field current        CommitLogEntry

---@return NeogitRepoState
local function empty_state()
  return {
    worktree_root = "",
    worktree_git_dir = "",
    git_dir = "",
    head = {
      branch = nil,
      detached = false,
      commit_message = nil,
      abbrev = nil,
      oid = nil,
      tag = {
        name = nil,
        oid = nil,
        distance = nil,
      },
    },
    upstream = {
      branch = nil,
      commit_message = nil,
      abbrev = nil,
      remote = nil,
      ref = nil,
      oid = nil,
      unmerged = { items = {} },
      unpulled = { items = {} },
    },
    pushRemote = {
      branch = nil,
      commit_message = nil,
      abbrev = nil,
      remote = nil,
      ref = nil,
      oid = nil,
      unmerged = { items = {} },
      unpulled = { items = {} },
    },
    untracked = { items = {} },
    unstaged = { items = {} },
    staged = { items = {} },
    stashes = { items = {} },
    recent = { items = {} },
    rebase = {
      items = {},
      onto = {},
      head = nil,
      current = nil,
    },
    sequencer = {
      items = {},
      head = nil,
      head_oid = nil,
      revert = false,
      cherry_pick = false,
    },
    merge = {
      items = {},
      head = nil,
      msg = "",
      branch = nil,
    },
    bisect = {
      items = {},
      finished = false,
      current = {},
    },
  }
end

---@class NeogitRepo
---@field lib               table
---@field state             NeogitRepoState
---@field worktree_root     string Project root, or  worktree
---@field worktree_git_dir  string Dir to watch for changes in worktree
---@field git_dir           string '.git/' directory for repo
---@field _refresh_task     NeogitTask|nil  Active refresh task (cancellable).
---@field _reveal           table|nil  Progressive Reveal of the Cold Open in flight (see Repo:_begin_wave).
---@field tmp_state         table
---@field refresh_callbacks function[]
---@field publish_callbacks function[] called as Sections are revealed under Progressive Reveal
local Repo = {}
Repo.__index = Repo

local instances = {}

-- Seeded lazily with the cwd of the FIRST Repo.instance()/`git.repo` access,
-- not at module load: loading order must not decide which repository the
-- libgit2 tasks see (require-chain timing used to pin this to whatever the
-- cwd happened to be when repository.lua was first pulled in). After the
-- seed, explicit Repo.instance(dir) calls move the binding; parameterless
-- calls keep it, so a status buffer's binding survives unrelated :cd's.
-- (A window-local `lcd` cannot serve here: nvim clears window lcd's on a
-- global `:cd`.)
local lastDir = nil

---@param dir? string
---@param opts? { autorefresh?: boolean } Set `autorefresh = false` when the
---caller is about to drive the first refresh itself (e.g. the status-buffer
---open path); suppresses the automatic dispatch_refresh on creation, which
---would otherwise be cancelled — after already spawning work — a few
---milliseconds later. Defaults to true, preserving the existing contract.
---@return NeogitRepo
function Repo.instance(dir, opts)
  -- Without an explicit dir and with no binding yet, seed from the current
  -- directory of this first access (see lastDir above for why this is lazy).
  if not dir and not lastDir then
    lastDir = vim.uv.cwd()
  end

  if dir and dir ~= lastDir then
    lastDir = dir
  end

  assert(lastDir, "No last dir")
  local cwd = vim.fs.normalize(lastDir)
  local instance = instances[cwd]
  if not instance then
    logger.debug("[REPO]: Registered Repository for: " .. cwd)
    instance = Repo.new(cwd)
    instances[cwd] = instance

    if not (opts and opts.autorefresh == false) then
      instance:dispatch_refresh()
    end
  elseif instance.worktree_root == "" then
    -- Registered outside a repository. Discovery is cached, so this is a
    -- table lookup until a `git init` is announced through
    -- cli.invalidate_repo_info; then the shell is completed in place, and
    -- every holder of the instance (status buffers, callbacks) sees the
    -- repository.
    local info = git.cli.repo_info(cwd)
    if info.inside then
      Repo.fill(instance, info)
    end
  end

  return instance
end

-- Use Repo.instance when calling directly to ensure it's registered
---@param dir string
---@return NeogitRepo
function Repo.new(dir)
  -- One discovery for all three paths (see cli.repo_info).
  return Repo._build(git.cli.repo_info(dir))
end

---@return NeogitRepo
function Repo._build(info)
  logger.debug("[REPO]: Initializing Repository")

  local instance = {
    lib = {},
    state = empty_state(),
    refresh_callbacks = {},
    publish_callbacks = {},
    _refresh_task = nil,
    _reveal = nil,
    -- False until the first refresh wave completes: lets the status buffer
    -- render a loading placeholder instead of an empty buffer at cold open
    -- (the first content render is gated on the whole wave, which includes
    -- fetching the HEAD commit info).
    _refreshed = false,
    tmp_state = util.weak_table("v"),
  }

  setmetatable(instance, Repo)
  Repo.fill(instance, info)

  for _, m in ipairs(modules) do
    require("neogit.lib.git." .. m).register(instance.lib)
  end

  return instance
end

---Give an instance its repository's paths. Used by the constructor and to
---complete an instance that was registered outside a repository and has
---become one since (see Repo.instance).
---@param instance NeogitRepo
---@param info { worktree_root: string, worktree_git_dir: string, git_dir: string, inside: boolean }
function Repo.fill(instance, info)
  instance.worktree_root = info.worktree_root
  instance.worktree_git_dir = info.worktree_git_dir
  instance.git_dir = info.git_dir
  instance.state.worktree_root = info.worktree_root
  instance.state.worktree_git_dir = info.worktree_git_dir
  instance.state.git_dir = info.git_dir
end

function Repo:reset()
  self.state = empty_state()
end

---@return NeogitPath
function Repo:worktree_git_path(...)
  return Path:new(self.worktree_git_dir):joinpath(...)
end

---@return NeogitPath
function Repo:git_path(...)
  return Path:new(self.git_dir):joinpath(...)
end

---The refresh wave: one task per registered module, all run concurrently.
---Tasks read through libgit2 (in-process) or the git CLI (long-tail reads,
---in-progress flows); `ctx.repo` is the per-cycle repository handle the
---libgit2 tasks share. A task that raises fails on its own: the other tasks
---still complete, and the wave finishes with that task's section as the
---task left it (the libgit2 tasks raise before touching state).
---@param filter table
---@param state NeogitRepoState
---@param ctx { repo: table?, decorations?: table }? the cycle's repository handle and, once a task needs it, its decoration map
---@return { name: string, run: fun() }[] in no particular order
function Repo:named_tasks(filter, state, ctx)
  local tasks = {}
  for name, fn in pairs(self.lib) do
    table.insert(tasks, {
      name = name,
      run = function()
        -- vim.uv.now() stands still during a synchronous wave; hrtime does not.
        local started = vim.uv.hrtime()

        fn(state, filter, ctx)

        logger.debug(("[REPO]: Refreshed %s in %d ms"):format(name, (vim.uv.hrtime() - started) / 1e6))
      end,
    })
  end

  return tasks
end

---@param filter table
---@param state NeogitRepoState
---@param ctx { repo: table? }?
---@return fun()[]
function Repo:tasks(filter, state, ctx)
  return vim.tbl_map(function(task)
    return task.run
  end, self:named_tasks(filter, state, ctx))
end

--------------------------------------------------------------------------------
-- Progressive Reveal (docs/adr/0002)
--------------------------------------------------------------------------------

-- The page order of the Sections a refresh wave feeds, each with the tasks
-- that compute it and the state fields that carry it. A Section is revealed
-- only once every Section above it has settled; tasks that feed nothing on
-- the page (hooks) take no part.
local PAGE = {
  {
    key = "head",
    fields = { "head", "upstream", "pushRemote" },
    tasks = { "update_branch_information", "update_tags" },
  },
  { key = "merge", fields = { "merge" }, tasks = { "update_merge_status" } },
  { key = "rebase", fields = { "rebase" }, tasks = { "update_rebase_status" } },
  { key = "sequencer", fields = { "sequencer" }, tasks = { "update_sequencer_status" } },
  { key = "bisect", fields = { "bisect" }, tasks = { "update_bisect_information" } },
  { key = "files", fields = { "untracked", "unstaged", "staged" }, tasks = { "update_status" } },
  { key = "recent", fields = { "recent" }, tasks = { "update_recent" } },
  { key = "stashes", fields = { "stashes" }, tasks = { "update_stashes" } },
}

-- A Cold Open whose first wave settles within this many ms of the wave's
-- start gets the single placeholder-to-content render, as before.
local REVEAL_GATE_MS = 250

local function section_settled(repo, reveal, section)
  for _, name in ipairs(section.tasks) do
    if repo.lib[name] and not reveal.settled[name] then
      return false
    end
  end
  return true
end

---Start (or continue) the Progressive Reveal of the Cold Open, from the
---wave identified by `start`. Returns nil on a warm refresh: nothing to
---reveal, the wave completes as one.
---
---The gate opens REVEAL_GATE_MS after the FIRST wave of the Cold Open
---started, unless the Cold Open settled first. A wave cancelled and
---restarted meanwhile (a watcher event) keeps the gate where it is.
---@param start integer wave id (ms timestamp)
---@return table|nil reveal
function Repo:_begin_wave(start)
  if self._refreshed then
    return nil
  end

  local reveal = self._reveal
  if reveal then
    reveal.wave = start
    reveal.settled = {}
    return reveal
  end

  reveal = { wave = start, settled = {}, published = {}, gate_open = false }
  self._reveal = reveal

  local delay = math.max(0, REVEAL_GATE_MS - (vim.uv.now() - start))
  reveal.gate_timer = vim.defer_fn(function()
    reveal.gate_timer = nil
    if self._reveal == reveal and not self._refreshed then
      reveal.gate_open = true
      self:_publish(reveal)
    end
  end, delay)

  return reveal
end

---Reveal every Section that has become due: walk the page from the top and
---publish, in order, each Section whose tasks have settled - stopping at the
---first one still in flight. Publishing copies the Section's fields out of
---the wave's working state into `state`, a snapshot later tasks cannot leak
---into; the buffer renders `state`, so what is visible is what is published.
---@return boolean whether anything was published
function Repo:_publish(reveal)
  local working = self:current_state(reveal.wave)
  local published = false

  for _, section in ipairs(PAGE) do
    if not reveal.published[section.key] then
      if not section_settled(self, reveal, section) then
        break
      end

      reveal.published[section.key] = true
      for _, field in ipairs(section.fields) do
        self.state[field] = vim.deepcopy(working[field])
      end
      published = true
    end
  end

  if published then
    for source, fn in pairs(self.publish_callbacks) do
      local ok, err = pcall(fn)
      if not ok then
        logger.warn(("[REPO]: publish callback from %s failed: %s"):format(source, tostring(err)))
      end
    end
  end

  return published
end

---A task of the wave finished - successfully or not: a failed task counts
---as settled, so the Sections below it are not held back by it.
function Repo:_task_settled(reveal, wave, name)
  if self._reveal ~= reveal or reveal.wave ~= wave then
    return
  end

  reveal.settled[name] = true
  if reveal.gate_open then
    self:_publish(reveal)
  end
end

---The Cold Open settled: the full wave's state replaces the revealed
---Sections, and the gate timer (if still pending) is dropped.
function Repo:_end_reveal()
  local reveal = self._reveal
  if reveal and reveal.gate_timer then
    if not reveal.gate_timer:is_closing() then
      reveal.gate_timer:stop()
      reveal.gate_timer:close()
    end
  end

  self._reveal = nil
  self.publish_callbacks = {}
end

---Whether the status buffer has Sections to show while the Cold Open is
---still in flight (the gate is open and the Head Line is published: nothing
---shows before it).
---@return boolean
function Repo:is_revealing()
  local reveal = self._reveal
  return reveal ~= nil and reveal.gate_open and reveal.published.head == true
end

---The Sections not yet revealed, for the renderer: they are pending, not
---empty - an empty file section means "No changes", a pending one means
---nothing yet. nil when nothing is pending.
---@return table<string, true>?
function Repo:pending_sections()
  local reveal = self._reveal
  if not reveal or not reveal.gate_open then
    return nil
  end

  local pending = {}
  for _, section in ipairs(PAGE) do
    if not reveal.published[section.key] then
      pending[section.key] = true
    end
  end
  return pending
end

function Repo:register_callback(source, fn)
  logger.debug("[REPO] Callback registered from " .. source)
  self.refresh_callbacks[source] = fn
end

function Repo:run_callbacks(id)
  for source, fn in pairs(self.refresh_callbacks) do
    logger.debug("[REPO]: (" .. id .. ") Running callback for " .. source)
    fn()
  end

  self.refresh_callbacks = {}
end

local DEFAULT_FILTER = ItemFilter.create { "*:*" }

local function timestamp()
  vim.uv.update_time()
  return vim.uv.now()
end

function Repo:current_state(id)
  if not self.tmp_state[id] then
    self.tmp_state[id] = vim.deepcopy(self.state)
  end
  return self.tmp_state[id]
end

function Repo:set_state(id)
  self.state = self:current_state(id)
end

function Repo:refresh(opts)
  if self.worktree_root == "" then
    logger.debug("[REPO] No git root found - skipping refresh")
    return
  end

  local git2 = require("neogit.lib.git2")

  -- libgit2 is required: without it every read task would fail, so skip the
  -- wave (neogit.open refuses to open and explains why).
  if not git2.probe().available then
    logger.debug("[REPO] libgit2 unavailable - skipping refresh")
    return
  end

  opts = opts or {}

  local start = timestamp()

  if opts.callback then
    self:register_callback(opts.source, opts.callback)
  end
  if opts.on_publish then
    self.publish_callbacks[opts.source] = opts.on_publish
  end

  -- Cancel any in-flight refresh.  This propagates to per-module sub-tasks
  -- which in turn kill the underlying git subprocesses (see Process:stop).
  if self._refresh_task and not self._refresh_task:done() then
    logger.debug("[REPO] (" .. start .. ") Cancelling in-flight refresh")
    self._refresh_task:cancel()
  end
  -- A wave can complete synchronously, inside run_all and before the
  -- assignment below: the cancelled wave must not be the one the completion
  -- callback finds here.
  self._refresh_task = nil

  local filter
  if opts.partial and opts.partial.update_diffs then
    filter = ItemFilter.create(opts.partial.update_diffs)
  else
    filter = DEFAULT_FILTER
  end

  -- Per-refresh-cycle repository handle (migration spec §3.3): opened at the
  -- start of the cycle, shared by the libgit2 tasks, released when the wave
  -- completes. ffi.gc frees the underlying git_repository when dropped.
  local ctx = nil
  local repo_handle = git2.open_repo(self.worktree_root, true)
  if repo_handle then
    ctx = { repo = repo_handle }
  end

  local state = self:current_state(start)
  local reveal = self:_begin_wave(start)
  local named = self:named_tasks(filter, state, ctx)

  -- Progressive Reveal of a slow Cold Open: every finished task may let
  -- Sections through (see Repo:_publish). A cancelled task finished nothing.
  local on_settled
  if reveal then
    on_settled = function(index, cancelled)
      if not cancelled then
        self:_task_settled(reveal, start, named[index].name)
      end
    end
  end

  self._refresh_task = a.util.run_all(
    vim.tbl_map(function(task)
      return task.run
    end, named),
    function()
      if ctx then
        ctx.repo = nil
      end

      if self._refresh_task and self._refresh_task:cancelled() then
        logger.debug("[REPO]: (" .. start .. ") Refresh cancelled before completion")
        return
      end

      logger.debug("[REPO]: (" .. start .. ") Refreshes complete in " .. timestamp() - start .. " ms")
      self:_end_reveal()
      self:set_state(start)
      self._refreshed = true
      self:run_callbacks(start)
    end,
    on_settled
  )
end

---@return NeogitTask
function Repo:dispatch_refresh(opts)
  self:refresh(opts)
  return self._refresh_task
end

return Repo
