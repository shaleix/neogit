-- :Neogit open (ADR-0006, .wayfinder/adr/0006): Repository Discovery is
-- in-process and the first refresh wave starts before the window. An
-- all-in-process wave settles inside open(), so the window opens straight
-- onto its content: no placeholder, no banner pulse, no git process at all.
local neogit = require("neogit")
local config = require("neogit.config")
local Repo = require("neogit.lib.git.repository")
local status_buf = require("neogit.buffers.status")
local transition = require("neogit.lib.banner_transition")

local function run(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }):wait()
  assert(r.code == 0, tostring(r.stderr))
end

-- A repository with one commit and one tracked file.
local function workdir()
  local dir = vim.fn.tempname()
  vim.uv.fs_mkdir(dir, 493)
  run(dir, "init", "-q", "-b", "main")
  run(dir, "config", "user.email", "t@t")
  run(dir, "config", "user.name", "t")
  vim.fn.writefile({ "one" }, dir .. "/tracked.txt")
  run(dir, "add", "tracked.txt")
  run(dir, "commit", "-qm", "init")
  return dir
end

-- A plain directory: no .git anywhere.
local function plain_dir()
  local dir = vim.fn.tempname()
  vim.uv.fs_mkdir(dir, 493)
  return dir
end

-- Count every git process while fn runs. cli.repo_info uses vim.system and
-- the command runner uses jobstart: both launchers are watched, so "zero"
-- means no git process of any kind.
local function spy_git(fn)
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

-- Observe every NeogitStatusRefreshed: how many fired, and whether the
-- status window was up at that moment.
local function observe_refreshed(dir)
  local seen = { count = 0, window_up_every_time = true }

  vim.api.nvim_create_autocmd("User", {
    pattern = "NeogitStatusRefreshed",
    callback = function()
      seen.count = seen.count + 1
      local buf = status_buf.instance(dir)
      seen.window_up_every_time = seen.window_up_every_time
        and buf ~= nil
        and buf.buffer ~= nil
        and buf.buffer:is_visible()
    end,
  })

  return seen
end

local function wait_refreshed(seen, count)
  return vim.wait(15000, function()
    return seen.count >= (count or 1)
  end, 10)
end

local function buffer_lines(buf)
  return buf.buffer:get_lines(0, -1, false)
end

local function buffer_contains(buf, needle)
  for _, line in ipairs(buffer_lines(buf)) do
    if line:find(needle, 1, true) then
      return true
    end
  end

  return false
end

local LOADING = "Loading repository state…"

-- Answer the Initialize prompt with `answer` while fn runs, and collect
-- what the user was told.
local function with_prompt(answer, fn)
  local input = require("neogit.lib.input")
  local notification = require("neogit.lib.notification")
  local real_permission, real_error = input.get_permission, notification.error
  local prompts, errors = {}, {}

  input.get_permission = function(msg)
    prompts[#prompts + 1] = msg
    return answer
  end
  notification.error = function(msg)
    errors[#errors + 1] = msg
  end

  local ok, err = pcall(fn)

  input.get_permission = real_permission
  notification.error = real_error
  assert(ok, err)

  return prompts, errors
end

neogit.setup { filewatcher = { enabled = false }, disable_context_highlighting = true }

describe(":Neogit open", function()
  after_each(function()
    transition.finish()
    vim.cmd("silent! %bwipeout!")
  end)

  it("opens straight onto the content without starting a single git process", function()
    -- The pulse guards on termguicolors; headless defaults it off.
    vim.o.termguicolors = true
    local dir = workdir()
    vim.cmd.cd(dir)
    local seen = observe_refreshed(dir)

    local buf, calls = spy_git(function()
      neogit.open { kind = "split" }
      return status_buf.instance(dir)
    end)

    assert.equal(0, #calls, "the whole open is in-process, got:\n" .. table.concat(calls, "\n"))
    assert.truthy(buf and buf.buffer and buf.buffer:is_visible(), "status buffer must be visible")
    assert.truthy(buffer_contains(buf, "Recent Commits"), "content must render at open")
    assert.falsy(buffer_contains(buf, LOADING), "no placeholder: nothing was waited for")
    assert.falsy(transition.is_active(), "no pulse: nothing was waited for")

    assert.equal(1, seen.count, "the first wave settles exactly once")
    assert.truthy(seen.window_up_every_time, "StatusRefreshed fires with the window up")

    local repo = Repo.instance(dir)
    assert.equal(vim.fn.resolve(dir), repo.worktree_root)
    assert.truthy(repo._refreshed, "repo must be refreshed")
    assert.equal(buf, status_buf.instance(), "the neogit.status singleton must be this buffer")
    assert.equal(
      vim.fn.resolve(dir) .. "/.git",
      vim.b[buf.buffer.handle].neogit_git_dir,
      "the buffer publishes its repository's git dir"
    )
  end)

  it("declining the init prompt notifies and opens nothing", function()
    local dir = plain_dir()
    vim.cmd.cd(dir)

    local prompts, errors = with_prompt(false, function()
      neogit.open { kind = "split" }
    end)

    assert.truthy(prompts[1] and prompts[1]:find("Initialize repository", 1, true), "must prompt for init")
    assert.truthy(
      errors[1] and errors[1]:find("not a git repository", 1, true),
      "must notify the not-a-repository error"
    )

    assert.falsy(status_buf.instance(dir), "no status buffer is created")
    assert.falsy(transition.is_active(), "no pulse is ever started")
    assert.falsy(vim.uv.fs_stat(dir .. "/.git"), "declining must not create a repository")
  end)

  it("accepting the init prompt creates the repository and opens onto it", function()
    local dir = plain_dir()
    vim.cmd.cd(dir)

    with_prompt(true, function()
      neogit.open { kind = "split" }
    end)

    assert.truthy(vim.uv.fs_stat(dir .. "/.git"), "the repository must be created")
    local repo = Repo.instance(dir)
    assert.equal(vim.fn.resolve(dir), repo.worktree_root, "the new repository must be discovered")
    assert.truthy(repo._refreshed)

    local buf = status_buf.instance(dir)
    assert.truthy(buf.buffer and buf.buffer:is_visible(), "buffer must be open")
    assert.equal(vim.fn.resolve(dir), buf.root, "the buffer must know its root")
    assert.falsy(buffer_contains(buf, LOADING), "content, not the placeholder")
    assert.falsy(transition.is_active())
  end)

  it("initializing from a popup's prompt gives that popup a real repository", function()
    local dir = plain_dir()
    vim.cmd.cd(dir)

    -- A statusline-style caller may have registered the directory before it
    -- was a repository: that shell must not stay empty after the init.
    assert.equal("", Repo.instance(dir, { autorefresh = false }).worktree_root)

    -- The example is about the path's discovery, not the popup UI: a real
    -- popup outlives its wave and interferes with the examples after it.
    local loaded = package.loaded
    local real_popup = loaded["neogit.popups.branch"]
    loaded["neogit.popups.branch"] = { create = function() end }

    local ok, err = pcall(function()
      with_prompt(true, function()
        neogit.open { "branch" }
      end)

      assert.truthy(vim.uv.fs_stat(dir .. "/.git"), "the repository must be created")
      local repo = Repo.instance(dir)
      assert.equal(vim.fn.resolve(dir), repo.worktree_root, "the repository must be discovered after init")
      assert.equal(vim.fn.resolve(dir) .. "/.git", repo.git_dir)

      -- The popup opens from the wave's completion: let the wave land here
      -- rather than in the middle of the next example.
      assert.truthy(
        vim.wait(15000, function()
          return repo._refresh_task ~= nil and repo._refresh_task:done()
        end, 10),
        "the popup path's refresh must settle"
      )
    end)

    loaded["neogit.popups.branch"] = real_popup
    assert(ok, err)
  end)

  it("shows the placeholder and the pulse only while a section is still in flight", function()
    vim.o.termguicolors = true
    local dir = workdir()
    vim.cmd.cd(dir)
    local seen = observe_refreshed(dir)

    -- ascii is drawn by `git log --graph`: the one section that still runs
    -- a process during a cold open.
    config.values.graph_style = "ascii"
    local ok, err = pcall(function()
      local buf, calls = spy_git(function()
        neogit.open { kind = "split" }
        return status_buf.instance(dir)
      end)

      assert.equal(1, #calls, "exactly the graph process, got:\n" .. table.concat(calls, "\n"))
      assert.truthy(calls[1]:find("log", 1, true), calls[1])
      assert.truthy(buf and buf.buffer and buf.buffer:is_visible(), "the window is up while waiting")
      assert.truthy(buffer_contains(buf, LOADING), "the placeholder renders while waiting")
      assert.falsy(buffer_contains(buf, "Recent Commits"), "no content before the wave settles")
      assert.truthy(transition.is_active(), "the pulse runs while waiting")
      assert.equal(0, seen.count, "nothing has settled yet")

      assert.truthy(wait_refreshed(seen), "the wave must settle")
      assert.truthy(buffer_contains(buf, "Recent Commits"), "content replaces the placeholder")
      assert.falsy(buffer_contains(buf, LOADING), "the placeholder is gone")
      assert.falsy(transition.is_active(), "the pulse is finished")
      assert.truthy(seen.window_up_every_time)
    end)
    config.values.graph_style = "unicode"

    assert(ok, err)
  end)

  it("raises nothing when the wave lands after the window is gone", function()
    local dir = workdir()
    vim.cmd.cd(dir)
    local seen = observe_refreshed(dir)

    config.values.graph_style = "ascii"
    local ok, err = pcall(function()
      neogit.open { kind = "split" }
      local buf = status_buf.instance(dir)
      assert.truthy(buffer_contains(buf, LOADING), "the wave is still in flight")

      -- The user quits while the graph process runs. bufhidden=wipe takes
      -- the buffer with its window.
      vim.cmd("silent! %bwipeout!")
      assert.falsy(vim.api.nvim_buf_is_valid(buf.buffer.handle), "the buffer is gone")

      -- The wave still settles, and nothing is redrawn onto the dead handle.
      assert.truthy(wait_refreshed(seen), "the wave must settle without raising")
    end)
    config.values.graph_style = "unicode"

    assert(ok, err)
    assert.falsy(transition.is_active())
  end)

  it("InitRepo switches an open status buffer onto the new repository", function()
    local dir = workdir()
    vim.cmd.cd(dir)
    neogit.open { kind = "split" }

    -- The InitRepo action asks for a directory, creates the repository
    -- there and moves the status buffer into it.
    local fresh = plain_dir()
    local input = require("neogit.lib.input")
    local real_dir, real_permission = input.get_user_input, input.get_permission
    input.get_user_input = function()
      return fresh
    end
    input.get_permission = function()
      return false
    end
    local ok, err = pcall(function()
      require("neogit.lib.git").init.init_repo()
    end)
    input.get_user_input, input.get_permission = real_dir, real_permission
    assert(ok, err)

    assert.truthy(vim.uv.fs_stat(fresh .. "/.git"), "the repository must be created")
    assert.truthy(
      vim.wait(15000, function()
        if vim.uv.cwd() ~= fresh then
          return false
        end
        local buf = status_buf.instance()
        local repo = Repo.instance(fresh)
        return buf ~= nil and buf.root ~= "" and repo.worktree_root ~= "" and repo._refreshed
      end, 10),
      "the status buffer must move to the new repository and settle there"
    )

    local buf = status_buf.instance()
    assert.equal(vim.fn.resolve(fresh), buf.root)
    assert.equal(vim.fn.resolve(fresh), Repo.instance(fresh).worktree_root)
    assert.truthy(buf.buffer and buf.buffer:is_visible())
    assert.falsy(buffer_contains(buf, LOADING), "the placeholder must be replaced")
  end)
end)
