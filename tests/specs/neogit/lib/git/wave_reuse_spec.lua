-- Targeted regressions for the status wave's cold-open cost
-- (NG-OPEN-7505017): the wave builds its commit-oid -> reference-name map
-- once and every listing in it reads that one - the log listings and
-- describe alike - never one built by an earlier wave or for another
-- repository; and the status pass computes a numstat diff only for a side
-- that has items to attach counts to, with the counts of a dirty tree
-- unchanged.
local ItemFilter = require("neogit.lib.item_filter")
local Repo = require("neogit.lib.git.repository")
local git2 = require("neogit.lib.git2")
local config = require("neogit.config")
local git = require("neogit.lib.git")
local lg2_log = require("neogit.lib.git.libgit2.log")
local lg2_status = require("neogit.lib.git.libgit2.status")
local lg2_tag = require("neogit.lib.git.libgit2.tag")

local function git_in(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }, { text = true }):wait()
  assert(r.code == 0, ("git %s: %s"):format(table.concat({ ... }, " "), r.stderr))
  return r.stdout
end

local function write(dir, path, text)
  vim.fn.writefile(vim.split(text, "\n", { trimempty = true }), dir .. "/" .. path)
end

local function repo()
  local dir = vim.fn.tempname()
  vim.uv.fs_mkdir(dir, 493)
  git_in(dir, "init", "-q", "-b", "main")
  git_in(dir, "config", "user.email", "t@t")
  git_in(dir, "config", "user.name", "t")
  return dir
end

local function commit(dir, msg, path, text)
  write(dir, path, text)
  git_in(dir, "add", "-A")
  git_in(dir, "commit", "-qm", msg)
  return vim.trim(git_in(dir, "rev-parse", "HEAD"))
end

local function settle(instance)
  assert.truthy(
    vim.wait(10000, function()
      return instance._refresh_task ~= nil and instance._refresh_task:done()
    end, 10),
    "the wave did not settle"
  )
  return instance
end

-- A first wave for `dir` (registers the instance) ...
local function wave(dir)
  return settle(Repo.instance(dir))
end

-- ... and a further wave of an instance.
local function wave_again(instance)
  instance:refresh()
  return settle(instance)
end

-- The first Recent Commits row that is a commit (Connector Rows carry none).
local function head_row(instance)
  for _, item in ipairs(instance.state.recent.items) do
    if item.commit then
      return item
    end
  end
  error("no commit row in Recent Commits")
end

-- `git diff [--cached] --numstat`: path -> { additions, deletions }.
local function numstat(dir, cached)
  local args = { "diff" }
  if cached then
    table.insert(args, "--cached")
  end
  table.insert(args, "--numstat")

  local out = {}
  for line in git_in(dir, unpack(args)):gmatch("[^\n]+") do
    local add, del, path = line:match("^(%S+)\t(%S+)\t(.+)$")
    if add then
      out[path] = { additions = tonumber(add) or add, deletions = tonumber(del) or del }
    end
  end
  return out
end

-- One status pass on `dir` with line counts on. Returns the state and how
-- many of each numstat diff the pass computed.
local function status_pass(dir)
  Repo.instance(dir, { autorefresh = false })
  local state = {
    worktree_root = dir,
    staged = { items = {} },
    unstaged = { items = {} },
    untracked = { items = {} },
  }
  local ctx = { repo = assert(git2.open_repo(dir, false)) }
  local tree_to_index = lg2_status.stats.tree_to_index
  local index_to_workdir = lg2_status.stats.index_to_workdir
  lg2_status.update_status(state, ItemFilter.create { "*:*" }, ctx)
  return state,
    lg2_status.stats.tree_to_index - tree_to_index,
    lg2_status.stats.index_to_workdir - index_to_workdir
end

local function item_named(items, name)
  for _, item in ipairs(items) do
    if item.name == name then
      return item
    end
  end
  error("no item named " .. name)
end

local function oids(items)
  return vim.tbl_map(function(item)
    return item.oid
  end, items)
end

describe("status wave: one reference map per wave", function()
  it("builds the decoration map once however many listings the wave has", function()
    local dir = repo()
    local base = commit(dir, "one", "a.txt", "a\n")
    commit(dir, "two", "a.txt", "a\nb\n")
    -- an upstream, so update_branch_information runs its six listings
    -- (libgit2 maps the merge ref through the configured remote)
    git_in(dir, "remote", "add", "origin", dir .. "-nowhere.git")
    git_in(dir, "update-ref", "refs/remotes/origin/main", base)
    git_in(dir, "config", "branch.main.remote", "origin")
    git_in(dir, "config", "branch.main.merge", "refs/heads/main")
    git_in(dir, "tag", "-a", "v1", "-m", "v1", base)

    local before = lg2_log.stats.decoration_builds
    local instance = wave(dir)

    -- the wave listed the log seven times and described HEAD ...
    assert.truthy(#instance.state.recent.items >= 2, "recent commits were listed")
    assert.equal("origin/main", instance.state.upstream.ref)
    assert.equal(1, #instance.state.upstream.unmerged.items, "one ahead of origin/main")
    assert.equal("v1", instance.state.head.tag.name)
    assert.truthy(head_row(instance).commit.ref_name:find("HEAD -> main", 1, true))
    -- ... over one map
    assert.equal(1, lg2_log.stats.decoration_builds - before)
  end)

  it("keeps building a map per listing outside any wave", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    commit(dir, "two", "a.txt", "a\nb\n")
    Repo.instance(dir, { autorefresh = false })

    local before = lg2_log.stats.decoration_builds
    local first = git.log.list({ "--max-count=1" })[1]
    local second = git.log.list({ "--max-count=1" })[1]
    assert.equal(2, lg2_log.stats.decoration_builds - before)
    assert.truthy(first.ref_name:find("HEAD -> main", 1, true))
    assert.same(first.ref_name, second.ref_name)
  end)

  it("reads refs that moved before the next wave, not the previous wave's map", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    commit(dir, "two", "a.txt", "a\nb\n")
    local instance = wave(dir)
    assert.falsy(head_row(instance).commit.ref_name:find("moved-in", 1, true), "fixture: no such branch yet")

    git_in(dir, "branch", "moved-in")
    wave_again(instance)
    assert.truthy(
      head_row(instance).commit.ref_name:find("moved-in", 1, true),
      "the new wave sees the new branch"
    )

    git_in(dir, "branch", "-D", "moved-in")
    wave_again(instance)
    assert.falsy(head_row(instance).commit.ref_name:find("moved-in", 1, true), "and its removal")
  end)

  it("reads each worktree's own repository", function()
    local main = repo()
    local main_head = commit(main, "main one", "a.txt", "a\n")
    git_in(main, "tag", "main-only-tag", main_head)

    local linked = main .. "-linked"
    git_in(main, "worktree", "add", "-q", linked, "-b", "linked-branch")
    local linked_head = commit(linked, "linked one", "b.txt", "b\n")
    git_in(linked, "tag", "linked-only-tag", linked_head)

    local main_row = head_row(wave(main)).commit.ref_name
    assert.truthy(main_row:find("HEAD -> main", 1, true), main_row)
    assert.truthy(main_row:find("tag: main-only-tag", 1, true), main_row)
    assert.falsy(main_row:find("linked-only-tag", 1, true), main_row)

    -- the global git.repo pointer names the linked worktree now
    local linked_row = head_row(wave(linked)).commit.ref_name
    assert.truthy(linked_row:find("HEAD -> linked-branch", 1, true), linked_row)
    assert.truthy(linked_row:find("tag: linked-only-tag", 1, true), linked_row)
    assert.falsy(linked_row:find("HEAD -> main", 1, true), linked_row)

    -- ... and the main worktree's next wave still reads its own HEAD
    local main_instance = Repo.instance(main)
    local main_again = head_row(wave_again(main_instance)).commit.ref_name
    assert.truthy(main_again:find("HEAD -> main", 1, true), main_again)
    assert.falsy(main_again:find("linked-branch", 1, true), main_again)

    git_in(main, "worktree", "remove", "--force", linked)
  end)

  it("decorates only the commits a reference points at", function()
    local dir = repo()
    commit(dir, "undecorated one", "a.txt", "a\n")
    commit(dir, "undecorated two", "a.txt", "a\nb\n")
    local head = commit(dir, "tip", "a.txt", "a\nb\nc\n")
    git_in(dir, "tag", "v-tip", head)

    local items = wave(dir).state.recent.items
    local by_subject = {}
    for _, item in ipairs(items) do
      if item.commit then
        by_subject[item.commit.subject] = item
      end
    end

    local tip = by_subject["tip"]
    assert.equal("main", tip.decoration.head, "HEAD -> main")
    assert.is_true(tip.decoration.locals["main"], "the branch the arrow names is a local")
    assert.are.same({ "v-tip" }, tip.decoration.tags)

    -- no reference: the empty decoration, as branch_info("") gives it
    local empty = { head = nil, locals = {}, remotes = {}, tags = {} }
    assert.is_true(vim.deep_equal(empty, by_subject["undecorated one"].decoration))
    assert.is_true(vim.deep_equal(empty, by_subject["undecorated two"].decoration))
    -- one table for all of them, as branch_info's memo always handed out
    assert.equal(by_subject["undecorated one"].decoration, by_subject["undecorated two"].decoration)
    assert.is_true(vim.deep_equal(git.log.branch_info("", git.remote.list()), empty))
  end)

  it("abbreviates each repository by its own setting", function()
    local seven = repo()
    commit(seven, "one", "a.txt", "a\n")
    local twelve = repo()
    commit(twelve, "one", "a.txt", "a\n")
    git_in(twelve, "config", "core.abbrev", "12")

    Repo.instance(seven, { autorefresh = false })
    assert.equal(7, git.log.abbreviated_size())
    -- the same editor cwd, another repository: not the first one's length
    Repo.instance(twelve, { autorefresh = false })
    assert.equal(12, git.log.abbreviated_size())
    assert.equal(12, #git.log.list({ "--max-count=1" })[1].abbreviated_commit)

    Repo.instance(seven, { autorefresh = false })
    assert.equal(7, git.log.abbreviated_size())
  end)

  it("describes HEAD identically from the wave's map and on its own", function()
    local dir = repo()
    commit(dir, "old", "a.txt", "a\n")
    local head = commit(dir, "new", "a.txt", "a\nb\n")
    git_in(dir, "tag", "-a", "old-tag", "-m", "old", head .. "~1")
    -- two tags on HEAD: the lexically smallest names it, like git describe
    git_in(dir, "tag", "z-light", head)
    git_in(dir, "tag", "a-light", head)
    Repo.instance(dir, { autorefresh = false })

    local ctx = { repo = assert(git2.open_repo(dir, false)) }
    assert.same({ lg2_tag.describe() }, { lg2_tag.describe(ctx) })
    local name, distance, oid = lg2_tag.describe(ctx)
    assert.equal("a-light", name)
    assert.equal(0, distance)
    assert.equal(head, oid)
  end)
end)

describe("status wave: upstream and pushRemote on the same commit", function()
  local function with_remote(dir, ref, oid)
    local remote = ref:match("^[^/]+")
    git_in(dir, "remote", "add", remote, dir .. "-" .. remote .. "-nowhere.git")
    git_in(dir, "update-ref", "refs/remotes/" .. ref, oid)
  end

  it("lists the range once and gives both refs the same commits", function()
    local dir = repo()
    local base = commit(dir, "base", "a.txt", "a\n")
    commit(dir, "ahead one", "a.txt", "a\nb\n")
    local head = commit(dir, "ahead two", "a.txt", "a\nb\nc\n")
    with_remote(dir, "origin/main", base)
    git_in(dir, "config", "branch.main.remote", "origin")
    git_in(dir, "config", "branch.main.merge", "refs/heads/main")
    git_in(dir, "config", "remote.pushDefault", "origin")
    git_in(dir, "config", "branch.main.pushRemote", "origin")

    local state = wave(dir).state
    assert.equal("origin/main", state.upstream.ref)
    assert.equal("origin/main", state.pushRemote.ref, "the two refs stay two on the page")
    assert.are.same({ head }, { state.upstream.unmerged.items[1].oid })
    assert.are.same(oids(state.upstream.unmerged.items), oids(state.pushRemote.unmerged.items))
    assert.equal(2, #state.pushRemote.unmerged.items)
    -- two refs stay two lists
    assert.not_equal(state.upstream.unmerged.items, state.pushRemote.unmerged.items)
    assert.equal(0, #state.upstream.unpulled.items)
    assert.equal(0, #state.pushRemote.unpulled.items)
  end)

  it("still lists both ranges when the two point at different commits", function()
    local dir = repo()
    local base = commit(dir, "base", "a.txt", "a\n")
    commit(dir, "ahead one", "a.txt", "a\nb\n")
    local head = commit(dir, "ahead two", "a.txt", "a\nb\nc\n")
    with_remote(dir, "origin/main", base) -- upstream: two behind
    with_remote(dir, "pushremote/main", head) -- pushRemote: level with HEAD
    git_in(dir, "config", "branch.main.remote", "origin")
    git_in(dir, "config", "branch.main.merge", "refs/heads/main")
    git_in(dir, "config", "remote.pushDefault", "pushremote")
    git_in(dir, "config", "branch.main.pushRemote", "pushremote")

    local state = wave(dir).state
    assert.equal("origin/main", state.upstream.ref)
    assert.equal("pushremote/main", state.pushRemote.ref)
    assert.equal(2, #state.upstream.unmerged.items)
    assert.equal(0, #state.pushRemote.unmerged.items)
    assert.equal(0, #state.upstream.unpulled.items)
    assert.equal(0, #state.pushRemote.unpulled.items)
  end)
end)

describe("status wave: numstat only where counts attach", function()
  local line_counts

  before_each(function()
    line_counts = config.values.status.file_line_counts
    config.values.status.file_line_counts = true
  end)

  after_each(function()
    config.values.status.file_line_counts = line_counts
  end)

  it("computes no numstat diff on a clean tree", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(0, tree_to_index)
    assert.equal(0, index_to_workdir)
    assert.equal(0, #state.staged.items + #state.unstaged.items + #state.untracked.items)
  end)

  it("computes no numstat diff when only untracked files exist", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    write(dir, "new.txt", "brand new\n")
    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(0, tree_to_index)
    assert.equal(0, index_to_workdir)
    assert.equal(1, #state.untracked.items)
    assert.equal(0, #state.staged.items + #state.unstaged.items)
  end)

  it("computes only the HEAD-tree <-> index diff when only the index changed", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    write(dir, "a.txt", "a\nb\nc\n")
    git_in(dir, "add", "a.txt")
    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(1, tree_to_index)
    assert.equal(0, index_to_workdir)
    assert.are.same(numstat(dir, true)["a.txt"], item_named(state.staged.items, "a.txt").stats)
  end)

  it("computes only the index <-> workdir diff when only the worktree changed", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    write(dir, "a.txt", "a\nb\nc\n")
    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(0, tree_to_index)
    assert.equal(1, index_to_workdir)
    assert.are.same(numstat(dir)["a.txt"], item_named(state.unstaged.items, "a.txt").stats)
  end)

  it("computes both for a file that is partly staged, with git's counts", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\n")
    write(dir, "a.txt", "a\nb\nc\n")
    git_in(dir, "add", "a.txt")
    write(dir, "a.txt", "a\nb\nc\nd\n")
    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(1, tree_to_index)
    assert.equal(1, index_to_workdir)
    assert.are.same({ additions = 2, deletions = 0 }, numstat(dir, true)["a.txt"])
    assert.are.same({ additions = 1, deletions = 0 }, numstat(dir)["a.txt"])
    assert.are.same(numstat(dir, true)["a.txt"], item_named(state.staged.items, "a.txt").stats)
    assert.are.same(numstat(dir)["a.txt"], item_named(state.unstaged.items, "a.txt").stats)
  end)

  it("keeps rename, deletion and binary semantics", function()
    local dir = repo()
    commit(dir, "one", "a.txt", "a\nb\nc\n")
    commit(dir, "gone", "gone.txt", "x\ny\n")
    local bin = assert(io.open(dir .. "/bin.dat", "wb"))
    bin:write("\0\1\2\3\4\5\6")
    bin:close()
    git_in(dir, "add", "bin.dat")
    git_in(dir, "commit", "-qm", "binary")

    -- staged: a rename without modification, and a deletion
    git_in(dir, "mv", "a.txt", "renamed.txt")
    git_in(dir, "rm", "-q", "gone.txt")
    -- unstaged: the renamed file modified on top, and the binary rewritten
    write(dir, "renamed.txt", "a\nb\nc\nd\n")
    local rewrite = assert(io.open(dir .. "/bin.dat", "wb"))
    rewrite:write("\0\9\9\9\9")
    rewrite:close()

    local state, tree_to_index, index_to_workdir = status_pass(dir)
    assert.equal(1, tree_to_index)
    assert.equal(1, index_to_workdir)

    local rename = item_named(state.staged.items, "renamed.txt")
    assert.equal("R", rename.mode)
    assert.are.same({ additions = 0, deletions = 0 }, rename.stats, "a pure rename counts 0/0")

    local deletion = item_named(state.staged.items, "gone.txt")
    assert.equal("D", deletion.mode)
    assert.are.same(numstat(dir, true)["gone.txt"], deletion.stats)
    assert.are.same({ additions = 0, deletions = 2 }, deletion.stats)

    local binary = item_named(state.unstaged.items, "bin.dat")
    assert.equal("M", binary.mode)
    assert.are.same(
      { additions = "-", deletions = "-" },
      numstat(dir)["bin.dat"],
      "fixture: git sees a binary"
    )
    -- Unchanged by the skipping, and as before it: a modified binary carries
    -- 0/0, not "no counts". (git prints "-"; libgit2 only flags a delta
    -- binary while loading its patch, after diff_numstat's flag check.)
    assert.are.same({ additions = 0, deletions = 0 }, binary.stats)

    local modified = item_named(state.unstaged.items, "renamed.txt")
    assert.are.same(numstat(dir)["renamed.txt"], modified.stats)
    assert.are.same({ additions = 1, deletions = 0 }, modified.stats)
  end)
end)
