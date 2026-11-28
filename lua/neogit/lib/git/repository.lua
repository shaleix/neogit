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
---@field provisional       boolean? Created without git discovery (two-phase open); paths empty until bind()
---@field _refresh_task     NeogitTask|nil  Active refresh task (cancellable).
---@field tmp_state         table
---@field refresh_callbacks function[]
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
---@param opts? { autorefresh?: boolean, provisional?: boolean } Set `autorefresh = false` when the
---caller is about to drive the first refresh itself (e.g. the status-buffer
---open path); suppresses the automatic dispatch_refresh on creation, which
---would otherwise be cancelled — after already spawning work — a few
---milliseconds later. Defaults to true, preserving the existing contract.
---Set `provisional = true` to register the instance WITHOUT spawning git
---(two-phase optimistic open); paths stay empty until Repo.bind fills them.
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
  if not instances[cwd] then
    logger.debug("[REPO]: Registered Repository for: " .. cwd)
    if opts and opts.provisional then
      instances[cwd] = Repo.new_provisional()
    else
      instances[cwd] = Repo.new(cwd)
    end

    if not (opts and opts.autorefresh == false) then
      instances[cwd]:dispatch_refresh()
    end
  end

  return instances[cwd]
end

-- Use Repo.instance when calling directly to ensure it's registered
---@param dir string
---@return NeogitRepo
function Repo.new(dir)
  -- One cached `git rev-parse` for all three paths (see cli.repo_info).
  return Repo._build(git.cli.repo_info(dir))
end

---Provisional twin of new(): registers the instance for the caller's
---directory WITHOUT spawning git - paths stay empty until Repo.bind fills
---them from the async discovery result (two-phase optimistic status open).
---Counts as cold (_refreshed = false), so the status buffer renders its
---loading state and starts the banner pulse immediately, and Repo:refresh
---no-ops on it (the worktree_root == "" guard) until the real metadata
---arrives. (Named new_provisional so the `provisional` INSTANCE field stays
---reachable: a Repo.provisional method would shadow it through the
---metatable.)
---@return NeogitRepo
function Repo.new_provisional()
  return Repo._build({ worktree_root = "", worktree_git_dir = "", git_dir = "", inside = false }, true)
end

---Shared constructor for new()/new_provisional(): shapes an instance from
---already-resolved repo metadata.
---@param info { worktree_root: string, worktree_git_dir: string, git_dir: string, inside: boolean }
---@param provisional boolean?
---@return NeogitRepo
function Repo._build(info, provisional)
  logger.debug("[REPO]: Initializing Repository")

  local instance = {
    lib = {},
    state = empty_state(),
    worktree_root = info.worktree_root,
    worktree_git_dir = info.worktree_git_dir,
    git_dir = info.git_dir,
    refresh_callbacks = {},
    _refresh_task = nil,
    -- False until the first refresh wave completes: lets the status buffer
    -- render a loading placeholder instead of an empty buffer at cold open
    -- (the first content render is gated on the whole wave, which includes
    -- fetching the HEAD commit info).
    _refreshed = false,
    provisional = provisional or nil,
    tmp_state = util.weak_table("v"),
  }

  instance.state.worktree_root = instance.worktree_root
  instance.state.worktree_git_dir = instance.worktree_git_dir
  instance.state.git_dir = instance.git_dir

  setmetatable(instance, Repo)

  for _, m in ipairs(modules) do
    require("neogit.lib.git." .. m).register(instance.lib)
  end

  return instance
end

---Bind a provisional instance to real repo metadata (the async discovery
---result of the two-phase open). Fills the paths in place, keeping table
---identity AND the instance-cache key (the directory it was created for) -
---the same key today's sync path would have used - so every existing and
---future Repo.instance(dir) caller, including the status buffer's
---render/refresh paths, sees the real repository.
---@param instance NeogitRepo
---@param info { worktree_root: string, worktree_git_dir: string, git_dir: string, inside: boolean }
function Repo.bind(instance, info)
  instance.worktree_root = info.worktree_root
  instance.worktree_git_dir = info.worktree_git_dir
  instance.git_dir = info.git_dir
  instance.state.worktree_root = info.worktree_root
  instance.state.worktree_git_dir = info.worktree_git_dir
  instance.state.git_dir = info.git_dir
  instance.provisional = nil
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
---@param ctx { repo: table? }?
---@return fun()[]
function Repo:tasks(filter, state, ctx)
  local tasks = {}
  for name, fn in pairs(self.lib) do
    table.insert(tasks, function()
      local start = vim.uv.now()

      fn(state, filter, ctx)

      logger.debug(("[REPO]: Refreshed %s in %d ms"):format(name, vim.uv.now() - start))
    end)
  end

  return tasks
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

  -- Cancel any in-flight refresh.  This propagates to per-module sub-tasks
  -- which in turn kill the underlying git subprocesses (see Process:stop).
  if self._refresh_task and not self._refresh_task:done() then
    logger.debug("[REPO] (" .. start .. ") Cancelling in-flight refresh")
    self._refresh_task:cancel()
  end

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

  self._refresh_task = a.util.run_all(self:tasks(filter, self:current_state(start), ctx), function()
    if ctx then
      ctx.repo = nil
    end

    if self._refresh_task and self._refresh_task:cancelled() then
      logger.debug("[REPO]: (" .. start .. ") Refresh cancelled before completion")
      return
    end

    logger.debug("[REPO]: (" .. start .. ") Refreshes complete in " .. timestamp() - start .. " ms")
    self:set_state(start)
    self._refreshed = true
    self:run_callbacks(start)
  end)
end

---@return NeogitTask
function Repo:dispatch_refresh(opts)
  self:refresh(opts)
  return self._refresh_task
end

return Repo
