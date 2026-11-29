-- :Neogit open end-to-end (ADR-0006, .wayfinder/adr/0006): a cold open
-- starts no git process, and the one kind of environment where Repository
-- Discovery must use the `git rev-parse` process still opens the right
-- repository.
local child_nvim = require("tests.util.child_nvim")
local e2e = require("tests.util.e2e")

-- Runs in the child before neogit.open(): count every git process either
-- launcher starts (vim.system for cli calls, jobstart for the command runner).
local PROCESS_SPY = [=[
  neogit_git_processes = {}
  local function record(cmd)
    if type(cmd) == "table" and cmd[1] == "git" then
      table.insert(neogit_git_processes, table.concat(cmd, " "))
    end
  end
  local real_system, real_jobstart = vim.system, vim.fn.jobstart
  vim.system = function(cmd, opts, on_exit)
    record(cmd)
    return real_system(cmd, opts, on_exit)
  end
  vim.fn.jobstart = function(cmd, opts)
    record(cmd)
    return real_jobstart(cmd, opts)
  end
]=]

-- Nothing outside the open may start a process: the watcher and the
-- background fetch are the two things that would.
local OPEN_ONLY = { filewatcher = { enabled = false }, auto_fetch = { enabled = false } }

local function content_rendered(nvim)
  return nvim:wait_until(
    [[
    (function()
      local instance = require("neogit.buffers.status").instance()
      local buffer = instance and instance.buffer
      if not (buffer and buffer:is_visible()) then
        return false
      end
      return table.concat(buffer:get_lines(0, -1, false), "\n"):find("Recent Commits", 1, true) ~= nil
    end)()
  ]],
    15000
  )
end

describe("Status Buffer open", function()
  local nvim

  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  it("cold opens onto its content without starting a git process", function()
    local workdir = e2e.repo()
    nvim = child_nvim.new()
    nvim:setup(workdir, OPEN_ONLY, PROCESS_SPY)

    assert.truthy(content_rendered(nvim), "content must render")

    local processes = nvim:lua("return neogit_git_processes")
    assert.equals(0, #processes, "the open is in-process, got:\n" .. vim.inspect(processes))
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)

  it("discovers through exactly one git process when a GIT_* variable requires it", function()
    local workdir = e2e.repo()

    -- libgit2 reads the config sources these name only with FROM_ENV, so
    -- discovery defers to git while any of them is set. The child inherits.
    local saved = vim.env.GIT_CONFIG_GLOBAL
    vim.env.GIT_CONFIG_GLOBAL = "/dev/null"

    nvim = child_nvim.new()
    nvim:setup(workdir, OPEN_ONLY, PROCESS_SPY)
    vim.env.GIT_CONFIG_GLOBAL = saved

    assert.truthy(content_rendered(nvim), "content must render")

    local processes = nvim:lua("return neogit_git_processes")
    assert.equals(1, #processes, vim.inspect(processes))
    assert.truthy(processes[1]:find("rev-parse --show-toplevel", 1, true), processes[1])
    assert.truthy(
      nvim:wait_until(
        ("require('neogit.lib.git.repository').instance(%q).worktree_root == %q"):format(workdir, workdir)
      ),
      "the status buffer must belong to the repository it was opened in"
    )
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)
end)
