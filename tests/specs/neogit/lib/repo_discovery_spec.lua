-- Repository Discovery parity (ADR-0006, .wayfinder/adr/0006): cli.repo_info
-- replaced the `git rev-parse` metadata batch with in-process libgit2
-- discovery. The two must agree directory layout by directory layout, and
-- the in-process path must not start a single process.
--
-- The reference is the real command, run here against the same fixtures:
--   git -C <dir> rev-parse --show-toplevel --absolute-git-dir
--                        --git-common-dir --is-inside-work-tree
local cli = require("neogit.lib.git").cli

-- Environment variables that select the `rev-parse` process (the libgit2
-- answer differs from git's under each of them).
local FALLBACK_ENV = {
  "GIT_DIR",
  "GIT_WORK_TREE",
  "GIT_COMMON_DIR",
  "GIT_CEILING_DIRECTORIES",
  "GIT_DISCOVERY_ACROSS_FILESYSTEM",
  "GIT_CONFIG_COUNT",
  "GIT_CONFIG_GLOBAL",
  "GIT_CONFIG_SYSTEM",
  "GIT_CONFIG_NOSYSTEM",
}

-- Harmless values: git answers exactly as it would without the variable,
-- so the reference computed under the same environment is the plain answer.
local HARMLESS = {
  GIT_DIR = "<gitdir>",
  GIT_WORK_TREE = "<root>",
  GIT_COMMON_DIR = "<gitdir>",
  GIT_CEILING_DIRECTORIES = "/nonexistent",
  GIT_DISCOVERY_ACROSS_FILESYSTEM = "0",
  GIT_CONFIG_COUNT = "0",
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_SYSTEM = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
}

local root

local function git(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }, { text = true }):wait()
  assert(r.code == 0, ("git %s failed: %s"):format(table.concat({ ... }, " "), r.stderr))
  return r
end

local function mkdir(path)
  vim.fn.mkdir(path, "p")
  return path
end

local function init(path)
  mkdir(path)
  git(path, "init", "-q", "-b", "main")
  git(path, "config", "user.email", "t@t")
  git(path, "config", "user.name", "t")
  return path
end

local function commit(path, file, content)
  vim.fn.writefile({ content }, path .. "/" .. file)
  git(path, "add", file)
  git(path, "commit", "-qm", "init")
end

local function at(rel)
  return root .. "/" .. rel
end

local function symlink(target, link)
  -- vim.uv.fs_symlink returns true on success (nil only on some versions)
  assert(vim.uv.fs_symlink(target, at(link)) ~= nil, "symlink failed: " .. link)
end

local function setup_layouts()
  root = vim.fn.tempname()
  vim.uv.fs_rmdir(root)

  -- plain: the workhorse repository
  init(at("plain"))
  commit(at("plain"), "f", "x")
  mkdir(at("plain/a/b/c"))
  symlink("plain", "sym") -- symlinked path component
  symlink("plain", "dirlink") -- a directory that is a symlink to a repo root

  -- plain-wt: linked worktree of plain
  git(at("plain"), "worktree", "add", "-q", at("plain-wt"), "-b", "wt")
  mkdir(at("plain-wt/sub"))

  -- parent: a repository with `plain` as a submodule
  init(at("parent"))
  commit(at("parent"), "p", "p")
  git(at("parent"), "-c", "protocol.file.allow=always", "submodule", "add", "-q", at("plain"), "deps/sub")
  mkdir(at("parent/deps/sub/x"))

  -- bare.git
  mkdir(at("bare.git"))
  git(at("bare.git"), "init", "-q", "--bare", ".")

  -- cwt: core.worktree pointing somewhere else
  init(at("cwt"))
  commit(at("cwt"), "f", "c")
  git(at("cwt"), "config", "core.worktree", at("cwt-wt"))
  mkdir(at("cwt-wt"))

  -- other: an unrelated repository (GIT_DIR target)
  init(at("other"))
  commit(at("other"), "o", "o")

  -- norepo: no repository anywhere up to /
  mkdir(at("norepo/x"))

  -- sp ace/ünïcødé
  init(at("sp ace/ünïcødé"))
  commit(at("sp ace/ünïcødé"), "s", "s")
end

---The reference: exactly the batch cli.repo_info used to spawn.
---@param start string
---@return { inside: boolean, worktree_root?: string, worktree_git_dir?: string, git_dir?: string }
local function reference(start)
  local r = vim
    .system({
      "git",
      "-C",
      start,
      "rev-parse",
      "--show-toplevel",
      "--absolute-git-dir",
      "--git-common-dir",
      "--is-inside-work-tree",
    }, { text = true })
    :wait()

  if r.code ~= 0 then
    return { inside = false }
  end

  local lines = vim.split(vim.trim(r.stdout), "\n", { plain = true })
  local common = vim.trim(lines[3])
  if not common:match("^/") then
    common = vim.fs.normalize(start .. "/" .. common)
  end

  return {
    inside = vim.trim(lines[4]) == "true",
    worktree_root = vim.trim(lines[1]),
    worktree_git_dir = vim.trim(lines[2]),
    git_dir = common,
  }
end

---Run fn with every process spawn counted. cli.repo_info used vim.system;
---the command builder uses jobstart - both are watched, so "zero" is about
---git processes of any kind.
local function counting_processes(fn)
  local real_system, real_jobstart = vim.system, vim.fn.jobstart
  local calls = {}

  local function record(cmd)
    if type(cmd) == "table" and cmd[1] == "git" then
      calls[#calls + 1] = table.concat(cmd, " ")
    end
  end

  vim.system = function(cmd, opts, on_exit)
    record(cmd)
    return real_system(cmd, opts, on_exit)
  end
  vim.fn.jobstart = function(cmd, opts)
    record(cmd)
    return real_jobstart(cmd, opts)
  end

  local ok, result = pcall(fn)
  vim.system = real_system
  vim.fn.jobstart = real_jobstart
  assert(ok, result)

  return result, calls
end

---A fresh discovery for `start`: drop the cached answer under the start
---directory and under the worktree root it was aliased to.
local function discover(start)
  cli.invalidate_repo_info(start)
  return counting_processes(function()
    return cli.repo_info(start)
  end)
end

---Assert discovery agrees with git on `start`, without a process.
local function assert_parity(start)
  local expected = reference(start)
  local info, calls = discover(start)

  assert.equal(
    0,
    #calls,
    ("discovery of %s must not start a process, got:\n%s"):format(start, table.concat(calls, "\n"))
  )
  assert.equal(expected.inside, info.inside, ("inside mismatch for %s"):format(start))

  if expected.inside then
    assert.equal(expected.worktree_root, info.worktree_root, "worktree_root")
    assert.equal(expected.worktree_git_dir, info.worktree_git_dir, "worktree_git_dir")
    -- git prints --git-common-dir relative to the start directory, so when
    -- the route in goes through a symlink the old resolution named the
    -- link's path; libgit2 names the physical one. Same directory either
    -- way, which is what the consumers of git_dir read from.
    assert.equal(vim.fn.resolve(expected.git_dir), vim.fn.resolve(info.git_dir), "git_dir")
  end
end

---The suite must exercise the in-process path: a developer shell that
---exports one of the fallback variables must not silently turn every
---example into a test of the process.
local saved_env = {}
local function clear_fallback_env()
  for _, name in ipairs(FALLBACK_ENV) do
    saved_env[name] = vim.env[name]
    vim.env[name] = nil
  end
end

local function restore_fallback_env()
  for _, name in ipairs(FALLBACK_ENV) do
    vim.env[name] = saved_env[name]
  end
end

describe("repository discovery: in-process parity with git rev-parse", function()
  before_each(function()
    clear_fallback_env()
    setup_layouts()
  end)

  after_each(restore_fallback_env)

  local layouts = {
    { "a plain repository from its root", "plain" },
    { "a plain repository from a nested subdirectory", "plain/a/b/c" },
    { "a path with a symlinked directory component", "sym/a/b" },
    { "a directory that is a symlink to a repository root", "dirlink" },
    { "a linked worktree from its root", "plain-wt" },
    { "a linked worktree from a subdirectory", "plain-wt/sub" },
    { "a submodule from its root", "parent/deps/sub" },
    { "a submodule from a subdirectory", "parent/deps/sub/x" },
    { "the parent of a submodule", "parent" },
    { "a path containing a space and non-ASCII characters", "sp ace/ünïcødé" },
  }

  for _, layout in ipairs(layouts) do
    it(("matches git for %s"):format(layout[1]), function()
      assert_parity(at(layout[2]))
    end)
  end

  local not_a_repository = {
    { "a bare repository", "bare.git" },
    { "the .git directory of a repository", "plain/.git" },
    { "a subdirectory of .git", "plain/.git/refs" },
    { ".git reached through a symlinked path component", "sym/.git" },
    { "the .git directory of a repository with core.worktree set", "cwt/.git" },
    { "a directory outside any repository", "norepo/x" },
  }

  for _, layout in ipairs(not_a_repository) do
    it(("reports %s as not a repository, like git"):format(layout[1]), function()
      assert_parity(at(layout[2]))
    end)
  end

  it("caches the answer under the start directory and the worktree root", function()
    local first, calls = counting_processes(function()
      return cli.repo_info(at("plain/a/b/c"))
    end)
    assert.equal(0, #calls, "discovery must not start a process")
    assert.equal(at("plain"), first.worktree_root)

    local _, later = counting_processes(function()
      assert.equal(first, cli.repo_info(at("plain/a/b/c")))
      assert.equal(first, cli.repo_info(at("plain")))
    end)
    assert.equal(0, #later, "a cached answer must not start a process")
  end)

  it("forgets a cached answer on request", function()
    local outside = cli.repo_info(at("norepo/x"))
    assert.is_false(outside.inside)

    git(at("norepo/x"), "init", "-q")
    cli.invalidate_repo_info(at("norepo/x"))

    local info, calls = counting_processes(function()
      return cli.repo_info(at("norepo/x"))
    end)
    assert.equal(0, #calls)
    assert.is_true(info.inside)
    assert.equal(at("norepo/x"), info.worktree_root)
  end)
end)

describe("repository discovery: the rev-parse process under git environment variables", function()
  before_each(function()
    clear_fallback_env()
    setup_layouts()
  end)

  after_each(restore_fallback_env)

  for _, name in ipairs(FALLBACK_ENV) do
    it(("spawns exactly one rev-parse process when %s is set"):format(name), function()
      local dir = init(at("env-repo"))
      commit(dir, "f", "x")

      local gitdir = discover(dir).worktree_git_dir
      vim.env[name] = HARMLESS[name]:gsub("<root>", dir):gsub("<gitdir>", gitdir)
      local expected = reference(dir)

      local info, calls = discover(dir)
      vim.env[name] = nil

      assert.equal(1, #calls, "expected one process, got:\n" .. table.concat(calls, "\n"))
      assert.truthy(calls[1]:find("rev-parse --show-toplevel", 1, true), calls[1])
      assert.equal(expected.inside, info.inside)
      assert.equal(expected.worktree_root, info.worktree_root)
      assert.equal(expected.worktree_git_dir, info.worktree_git_dir)
      assert.equal(expected.git_dir, info.git_dir)
    end)
  end

  it("reports git's GIT_DIR answer, not the start directory's repository", function()
    local dir = init(at("env-cwd"))
    commit(dir, "f", "x")
    local other = init(at("env-other"))
    commit(other, "o", "o")

    vim.env.GIT_DIR = other .. "/.git"
    local expected = reference(dir)
    assert.equal(other .. "/.git", expected.git_dir, "fixture: GIT_DIR must redirect discovery")

    local info = discover(dir)
    vim.env.GIT_DIR = nil

    assert.equal(expected.git_dir, info.git_dir)
    assert.equal(expected.worktree_root, info.worktree_root)
  end)
end)
