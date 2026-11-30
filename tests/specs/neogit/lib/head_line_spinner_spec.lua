-- The Head Line never presents a divergence mark that is not current: while
-- a refresh wave is queued or running, the mark's place shows a spinner -
-- on a re-open's very first frame, during a warm refresh with a process in
-- flight, and on a Cold Open's revealed Sections until the wave settles.
local neogit = require("neogit")
local Repo = require("neogit.lib.git.repository")
local status_buf = require("neogit.buffers.status")
local spinner = require("neogit.lib.spinner")
local a = require("neogit.lib.async")

local function git_in(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }, { text = true }):wait()
  assert(r.code == 0, ("git %s: %s"):format(table.concat({ ... }, " "), r.stderr))
  return r.stdout
end

local function write(dir, path, text)
  vim.fn.writefile(vim.split(text, "\n", { trimempty = true }), dir .. "/" .. path)
end

-- A repository whose main is level with origin/main: the Head Line shows ✓.
local function synced_repo()
  local dir = vim.fn.tempname()
  vim.uv.fs_mkdir(dir, 493)
  git_in(dir, "init", "-q", "-b", "main")
  git_in(dir, "config", "user.email", "t@t")
  git_in(dir, "config", "user.name", "t")
  write(dir, "a.txt", "a\n")
  git_in(dir, "add", "-A")
  git_in(dir, "commit", "-qm", "one")
  git_in(dir, "remote", "add", "origin", dir .. "-nowhere.git")
  git_in(dir, "update-ref", "refs/remotes/origin/main", vim.trim(git_in(dir, "rev-parse", "HEAD")))
  git_in(dir, "config", "branch.main.remote", "origin")
  git_in(dir, "config", "branch.main.merge", "refs/heads/main")
  return dir
end

local function head_line(buf)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false)) do
    if line:find("→ main", 1, true) then
      return line
    end
  end
  error(
    "no Head Line in the buffer:\n"
      .. table.concat(vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false), "\n")
  )
end

-- nil until the Head Line is on screen (the placeholder has none)
local function head_line_or_nil(buf)
  if not buf.buffer then
    return nil
  end
  local ok, line = pcall(head_line, buf)
  return ok and line or nil
end

local function shows_spinner(line)
  for _, frame in ipairs(spinner.FRAMES) do
    if line:find(frame, 1, true) then
      return true
    end
  end
  return false
end

local function shows_in_sync(line)
  return line:find("✓", 1, true) ~= nil
end

local sleep = a.wrap(function(ms, cb)
  vim.defer_fn(cb, ms)
end, 2)

-- A task that yields for `ms`: the wave is then in flight across turns,
-- the way one with a git process inside is.
local function slow_down(repo, name, ms)
  local original = repo.lib[name]
  repo.lib[name] = function(state, filter, ctx)
    sleep(ms)
    return original(state, filter, ctx)
  end
end

-- A task that blocks the main thread for `ms`: the wave is in flight, but
-- nothing can be painted until it is over.
local function block_for(repo, name, ms)
  local original = repo.lib[name]
  repo.lib[name] = function(state, filter, ctx)
    local deadline = vim.uv.hrtime() + ms * 1e6
    while vim.uv.hrtime() < deadline do
    end
    return original(state, filter, ctx)
  end
end

local function observe(dir)
  local seen = { count = 0 }
  vim.api.nvim_create_autocmd("User", {
    pattern = "NeogitStatusRefreshed",
    callback = function()
      seen.count = seen.count + 1
    end,
  })
  return seen
end

local function wait_count(seen, count)
  return vim.wait(10000, function()
    return seen.count >= count
  end, 5)
end

-- Count the buffer's redraws while fn runs.
local function counting_redraws(fn)
  local real = status_buf.redraw
  local count = 0
  status_buf.redraw = function(self, ...)
    count = count + 1
    return real(self, ...)
  end

  local ok, err = pcall(fn)
  status_buf.redraw = real
  assert(ok, err)

  return count
end

neogit.setup { filewatcher = { enabled = false }, disable_context_highlighting = true }

describe("Head Line while a refresh wave is queued or running", function()
  after_each(function()
    vim.cmd("silent! %bwipeout!")
  end)

  it("shows the mark, never a spinner, for a Cold Open that settles in-process", function()
    local dir = synced_repo()
    vim.cmd.cd(dir)
    local seen = observe(dir)

    neogit.open { kind = "split" }
    local buf = status_buf.instance(dir)

    assert.equal(1, seen.count, "fixture: the wave settled inside open()")
    assert.truthy(shows_in_sync(head_line(buf)), head_line(buf))
    assert.falsy(shows_spinner(head_line(buf)))
    assert.is_nil(buf._spinner_timer, "nothing to animate")
  end)

  it("waits with the spinner from a re-open's first frame until its refresh settles", function()
    local dir = synced_repo()
    vim.cmd.cd(dir)
    local seen = observe(dir)
    neogit.open { kind = "split" }
    assert.truthy(wait_count(seen, 1))
    local buf = status_buf.instance(dir)
    assert.truthy(shows_in_sync(head_line(buf)), "fixture: in sync")

    -- The refresh behind the re-open takes a while ...
    block_for(Repo.instance(dir), "update_status", 150)
    neogit.close()
    vim.wait(20)

    neogit.open { kind = "split" }

    -- ... and the window does not open on last wave's mark in the meantime
    local line = head_line(buf)
    assert.truthy(shows_spinner(line), "the Head Line opens on its spinner:\n" .. line)
    assert.falsy(shows_in_sync(line), "not on the previous wave's ✓:\n" .. line)
    assert.truthy(buf._spinner_timer ~= nil, "the spinner is animating")

    assert.truthy(wait_count(seen, 2), "the refresh settles")
    line = head_line(buf)
    assert.truthy(shows_in_sync(line), "the mark is back:\n" .. line)
    assert.falsy(shows_spinner(line), "no spinner once settled:\n" .. line)
    assert.is_nil(buf._spinner_timer, "the spinner stopped at Settled")
  end)

  it("shows the spinner while a warm refresh is in flight, and stops when it settles", function()
    local dir = synced_repo()
    vim.cmd.cd(dir)
    local seen = observe(dir)
    neogit.open { kind = "split" }
    assert.truthy(wait_count(seen, 1))
    local buf = status_buf.instance(dir)

    slow_down(Repo.instance(dir), "update_status", 400)
    buf:refresh()
    assert.truthy(
      vim.wait(2000, function()
        return shows_spinner(head_line(buf))
      end, 5),
      "the spinner replaces the mark while the wave is in flight:\n" .. head_line(buf)
    )
    assert.falsy(shows_in_sync(head_line(buf)))

    assert.truthy(wait_count(seen, 2), "the wave settles")
    assert.truthy(shows_in_sync(head_line(buf)))

    -- ... and nothing keeps redrawing afterwards
    local redraws = counting_redraws(function()
      vim.wait(3 * spinner.INTERVAL)
    end)
    assert.equal(0, redraws, "the spinner timer stopped at Settled")
    assert.is_nil(buf._spinner_timer)
  end)

  it("keeps the revealed Head Line on the spinner until a Cold Open's wave settles", function()
    local dir = synced_repo()
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_recent", 1000)
    local seen = observe(dir)

    neogit.open { kind = "split" }
    local buf = status_buf.instance(dir)

    -- Progressive Reveal's gate opens with the Head Line settled on its own
    assert.truthy(
      vim.wait(5000, function()
        return head_line_or_nil(buf)
      end, 10),
      "the Head Line is revealed"
    )
    local line = head_line(buf)
    assert.truthy(shows_spinner(line), "revealed, but the wave is still running:\n" .. line)
    assert.falsy(shows_in_sync(line))

    assert.truthy(wait_count(seen, 1), "the wave settles")
    assert.truthy(shows_in_sync(head_line(buf)))
    assert.falsy(shows_spinner(head_line(buf)))
  end)

  it("stops the spinner when the buffer is closed mid-wave", function()
    local dir = synced_repo()
    vim.cmd.cd(dir)
    local seen = observe(dir)
    neogit.open { kind = "split" }
    assert.truthy(wait_count(seen, 1))
    local buf = status_buf.instance(dir)

    slow_down(Repo.instance(dir), "update_status", 400)
    buf:refresh()
    assert.truthy(vim.wait(2000, function()
      return buf._spinner_timer ~= nil
    end, 5))

    neogit.close()
    assert.is_nil(buf._spinner_timer, "no timer outlives the buffer")
  end)
end)
