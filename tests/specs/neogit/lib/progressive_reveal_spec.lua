-- Progressive Reveal (docs/adr/0002-progressive-reveal.md): a Cold Open
-- whose first Refresh Wave outlives the 250ms gate shows its Sections in
-- page order as they settle, instead of nothing until Settled.
local neogit = require("neogit")
local config = require("neogit.config")
local Repo = require("neogit.lib.git.repository")
local status_buf = require("neogit.buffers.status")
local transition = require("neogit.lib.banner_transition")
local spinner = require("neogit.lib.spinner")
local a = require("neogit.lib.async")

local GATE_MS = 250
local LOADING = "Loading repository state…"
local HEAD_LINE = "→ main"

local function run(dir, ...)
  local r = vim.system({ "git", "-C", dir, ... }):wait()
  assert(r.code == 0, tostring(r.stderr))
end

-- One commit on main; optionally a stash and/or an untracked file.
local function workdir(opts)
  opts = opts or {}
  local dir = vim.fn.tempname()
  vim.uv.fs_mkdir(dir, 493)
  run(dir, "init", "-q", "-b", "main")
  run(dir, "config", "user.email", "t@t")
  run(dir, "config", "user.name", "t")
  vim.fn.writefile({ "one" }, dir .. "/tracked.txt")
  run(dir, "add", "tracked.txt")
  run(dir, "commit", "-qm", "init commit")
  if opts.stash then
    vim.fn.writefile({ "stashed" }, dir .. "/tracked.txt")
    run(dir, "stash", "-q")
  end
  if opts.untracked then
    vim.fn.writefile({ "new" }, dir .. "/untracked.txt")
  end
  return dir
end

-- Awaitable delay, resumable from a refresh task (tasks run as coroutines).
local sleep = a.wrap(function(ms, cb)
  vim.defer_fn(cb, ms)
end, 2)

-- Make the refresh task `name` take `ms` longer to settle.
local function slow_down(repo, name, ms)
  local original = repo.lib[name]
  repo.lib[name] = function(state, filter, ctx)
    sleep(ms)
    return original(state, filter, ctx)
  end
end

-- Make the refresh task `name` fail after `ms`.
local function fail_after(repo, name, ms)
  repo.lib[name] = function()
    sleep(ms)
    error("simulated task failure", 0)
  end
end

local function buffer_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false), "\n")
end

local function contains(buf, needle)
  return buffer_text(buf):find(needle, 1, true) ~= nil
end

-- 1-based buffer line of the first row containing `needle`, or nil.
local function line_of(buf, needle)
  local lines = vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false)
  for i, line in ipairs(lines) do
    if line:find(needle, 1, true) then
      return i
    end
  end
  return nil
end

local function wait_for(buf, needle, timeout)
  return vim.wait(timeout or 5000, function()
    return contains(buf, needle)
  end, 10)
end

local function cursor_line(buf)
  local line
  buf.buffer:win_call(function()
    line = vim.api.nvim_win_get_cursor(0)[1]
  end)
  return line
end

-- The page without the Head Line: while a refresh wave is in flight only
-- the Head Line's divergence mark may differ (it shows its spinner).
local function sections_text(buf)
  local lines = {}
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false)) do
    if not line:find(HEAD_LINE, 1, true) then
      lines[#lines + 1] = line
    end
  end
  return table.concat(lines, "\n")
end

local function head_line_is_waiting(buf)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf.buffer.handle, 0, -1, false)) do
    if line:find(HEAD_LINE, 1, true) then
      for _, frame in ipairs(spinner.FRAMES) do
        if line:find(frame, 1, true) then
          return true
        end
      end
    end
  end
  return false
end

local function cursor_text(buf)
  local line = vim.api.nvim_buf_get_lines(buf.buffer.handle, cursor_line(buf) - 1, cursor_line(buf), false)[1]
  return (line or ""):gsub("%s+$", "")
end

local function observe_refreshed(dir)
  local seen = { count = 0 }

  vim.api.nvim_create_autocmd("User", {
    pattern = "NeogitStatusRefreshed",
    callback = function()
      seen.count = seen.count + 1
    end,
  })

  return seen
end

-- Count the buffer's redraws while fn runs and until the next Settled.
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

-- Run fn with errors thrown by scheduled callbacks swallowed: a failing
-- refresh task is re-thrown on the event loop by design, which the test
-- harness would otherwise report.
local function swallowing_scheduled_errors(fn)
  local real = vim.schedule
  vim.schedule = function(cb)
    return real(function()
      pcall(cb)
    end)
  end

  local ok, err = pcall(fn)
  vim.schedule = real
  assert(ok, err)
end

-- Open the status buffer with the repo instance in hand (to slow tasks
-- down before the first wave starts).
local function open(dir)
  local repo = Repo.instance(dir, { autorefresh = false })
  neogit.open { kind = "split" }
  return status_buf.instance(dir), repo
end

neogit.setup { filewatcher = { enabled = false }, disable_context_highlighting = true }

describe("Progressive Reveal", function()
  after_each(function()
    transition.finish()
    vim.cmd("silent! %bwipeout!")
  end)

  it("renders once when the first wave settles inside the gate", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local seen = observe_refreshed(dir)

    local buf, repo
    local redraws = counting_redraws(function()
      buf, repo = open(dir)
    end)

    assert.truthy(contains(buf, HEAD_LINE), "content is on screen when open() returns")
    assert.truthy(contains(buf, "Recent Commits"))
    assert.truthy(contains(buf, "Stashes"))
    assert.equal(0, redraws, "a single render: nothing to reveal step by step")
    assert.equal(1, seen.count)

    -- and the gate time passing changes nothing
    vim.wait(GATE_MS * 2)
    assert.equal(0, redraws)
    assert.equal(1, seen.count)
    assert.is_nil(repo._reveal)
    assert.is_nil(repo:pending_sections())
    assert.falsy(repo:is_revealing())
  end)

  it("reveals the settled Sections in page order while one is still in flight", function()
    -- The pulse guards on termguicolors; headless defaults it off.
    vim.o.termguicolors = true
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_recent", 1200)
    local seen = observe_refreshed(dir)

    local buf = open(dir)
    assert.truthy(contains(buf, LOADING), "placeholder before the gate")
    assert.falsy(repo:is_revealing())
    assert.equal(0, seen.count)
    assert.truthy(transition.is_active(), "the pulse runs from the start")

    -- The gate opens: everything above Recent Commits has settled.
    assert.truthy(wait_for(buf, "No changes"), "the Head Line and the file Sections must be revealed")
    assert.truthy(contains(buf, HEAD_LINE), "the Head Line leads")
    assert.falsy(contains(buf, LOADING), "the loading line is gone once something is shown")
    assert.falsy(contains(buf, "Recent Commits"), "Recent Commits is still in flight")
    assert.falsy(contains(buf, "Stashes"), "a Section below a pending one waits for it")
    assert.truthy(repo:is_revealing())
    assert.same({ recent = true, stashes = true }, repo:pending_sections())
    assert.truthy(transition.is_active(), "the pulse keeps running until Settled")
    assert.equal(0, seen.count, "nothing has settled")
    local head_row = line_of(buf, HEAD_LINE)

    -- Settled: the rest arrives, below what was already there.
    assert.truthy(
      vim.wait(10000, function()
        return seen.count == 1
      end, 10),
      "the wave must settle"
    )
    assert.truthy(contains(buf, "Recent Commits"))
    assert.truthy(contains(buf, "Stashes"))
    assert.equal(head_row, line_of(buf, HEAD_LINE), "revealed rows never move")
    assert.falsy(transition.is_active())
    assert.is_nil(repo._reveal)
    assert.is_nil(repo:pending_sections())
    assert.equal(head_row + 1 < line_of(buf, "Recent Commits"), true, "content grows at the bottom")
  end)

  it("shows the Head Line alone while a Section above the files is still in flight", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_rebase_status", 1000)
    local seen = observe_refreshed(dir)

    local buf = open(dir)
    assert.truthy(wait_for(buf, HEAD_LINE, 5000), "the Head Line appears on its own")
    assert.falsy(contains(buf, LOADING))
    assert.falsy(contains(buf, "No changes"), "a pending Section above holds the file Sections back")
    assert.falsy(contains(buf, "Recent Commits"))
    assert.falsy(contains(buf, "Stashes"))
    assert.same(
      { rebase = true, sequencer = true, bisect = true, files = true, recent = true, stashes = true },
      repo:pending_sections()
    )

    assert.truthy(vim.wait(10000, function()
      return seen.count == 1
    end, 10))
    assert.truthy(contains(buf, "No changes"))
    assert.truthy(contains(buf, "Recent Commits"))
  end)

  it("counts a failed task as settled, so it does not hold back the Sections below", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    fail_after(repo, "update_rebase_status", 600)
    slow_down(repo, "update_recent", 1300)
    local seen = observe_refreshed(dir)

    local buf
    swallowing_scheduled_errors(function()
      buf = open(dir)

      assert.truthy(wait_for(buf, HEAD_LINE, 5000), "the Head Line appears first")
      assert.falsy(contains(buf, "No changes"), "while the task is in flight, the files wait")

      -- The task failed: that is the end of it as far as the page is concerned.
      assert.truthy(wait_for(buf, "No changes"), "the file Sections come through after the failure")
      assert.falsy(contains(buf, "Recent Commits"), "the Section still in flight stays pending")
      assert.truthy(repo:is_revealing())

      assert.truthy(vim.wait(10000, function()
        return seen.count == 1
      end, 10))
    end)

    assert.truthy(contains(buf, "Recent Commits"))
    assert.is_nil(repo._reveal)
  end)

  it("publishes Sections as snapshots later tasks cannot leak into", function()
    local dir = workdir()
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })

    -- A late task meddling with a Section that is already on screen.
    local original = repo.lib.update_stashes
    repo.lib.update_stashes = function(state, filter, ctx)
      sleep(700)
      original(state, filter, ctx)
      state.head.branch = "leaked"
    end
    slow_down(repo, "update_recent", 1300)

    local buf = open(dir)
    assert.truthy(wait_for(buf, "No changes"), "the file Sections are revealed first")
    assert.truthy(contains(buf, HEAD_LINE), "the Head Line is published")
    vim.wait(1000) -- the meddling task has settled; Recent Commits has not
    assert.truthy(repo:is_revealing(), "still in flight")
    assert.truthy(contains(buf, HEAD_LINE), "what is on screen stays what was published")
    assert.falsy(contains(buf, "→ leaked"))
    assert.equal("main", repo.state.head.branch)

    -- Settled: the wave's own state replaces the snapshots.
    assert.truthy(wait_for(buf, "→ leaked", 5000))
    assert.falsy(repo:is_revealing())
  end)

  it("keeps the gate open across a restarted wave and shows no placeholder again", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_recent", 1200)
    local seen = observe_refreshed(dir)

    local buf = open(dir)
    assert.truthy(wait_for(buf, "No changes"), "the gate opens")
    local reveal = repo._reveal
    assert.truthy(reveal and reveal.gate_open)

    -- A watcher-style restart while the wave is in flight.
    buf:refresh()
    assert.equal(reveal, repo._reveal, "the same Cold Open, the same gate")
    assert.truthy(repo._reveal.gate_open, "the gate does not close again")
    assert.truthy(contains(buf, HEAD_LINE), "what was revealed stays")
    assert.truthy(contains(buf, "No changes"))
    assert.falsy(contains(buf, LOADING), "no placeholder again")
    assert.falsy(contains(buf, "Recent Commits"), "the cancelled wave published nothing")

    assert.truthy(vim.wait(10000, function()
      return seen.count == 1
    end, 10))
    assert.truthy(contains(buf, "Recent Commits"))
    assert.is_nil(repo._reveal)
  end)

  it("never reveals on a warm refresh", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local buf, repo = open(dir)
    assert.truthy(contains(buf, "Recent Commits"))
    local before = sections_text(buf)

    slow_down(repo, "update_recent", 300)
    buf:refresh()
    -- In flight: the page stays exactly as it was. The only thing that
    -- moves is the Head Line's divergence mark, which shows its spinner.
    assert.truthy(
      vim.wait(2000, function()
        return head_line_is_waiting(buf)
      end, 5),
      "the Head Line waits while the wave is in flight"
    )
    assert.equal(before, sections_text(buf), "the previous state stays on screen, whole")
    assert.falsy(contains(buf, LOADING))
    assert.is_nil(repo._reveal, "no Progressive Reveal on a warm refresh")

    assert.truthy(vim.wait(10000, function()
      return repo._refresh_task and repo._refresh_task:done()
    end, 10))
    assert.falsy(head_line_is_waiting(buf), "the mark is back at Settled")
    assert.truthy(contains(buf, "Recent Commits"))
  end)

  it("lands on the first File Section as soon as it is revealed, then stays", function()
    local dir = workdir { untracked = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_recent", 1000)
    local seen = observe_refreshed(dir)

    local buf = open(dir)
    assert.equal(1, cursor_line(buf), "no Section yet: the cursor is left alone")
    assert.truthy(wait_for(buf, "Untracked files"))
    assert.truthy(
      cursor_text(buf):find("Untracked files", 1, true),
      "anchored on the File Section: " .. cursor_text(buf)
    )

    assert.truthy(vim.wait(10000, function()
      return seen.count == 1
    end, 10))
    assert.truthy(cursor_text(buf):find("Untracked files", 1, true), "still on the File Section at Settled")
  end)

  it("re-applies to the first Section once one exists, unless the user moved the cursor", function()
    local dir = workdir { stash = true }
    vim.cmd.cd(dir)
    local repo = Repo.instance(dir, { autorefresh = false })
    slow_down(repo, "update_recent", 1000)
    local seen = observe_refreshed(dir)

    local buf = open(dir)
    assert.truthy(wait_for(buf, "No changes"), "Head Line only: not a Section")
    assert.equal(1, cursor_line(buf), "nothing to anchor on yet")

    assert.truthy(vim.wait(10000, function()
      return seen.count == 1
    end, 10))
    assert.truthy(
      cursor_text(buf):find("Recent Commits", 1, true),
      "anchored on the first Section: " .. cursor_text(buf)
    )

    -- A user move during the reveal wins over the anchor.
    vim.cmd("silent! %bwipeout!")
    transition.finish()
    local dir2 = workdir { untracked = true }
    vim.cmd.cd(dir2)
    local repo2 = Repo.instance(dir2, { autorefresh = false })
    slow_down(repo2, "update_recent", 1000)
    local seen2 = observe_refreshed(dir2)

    local buf2 = open(dir2)
    assert.truthy(wait_for(buf2, "Untracked files"))
    buf2.buffer:win_call(function()
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      -- A user's move raises CursorMoved; this headless harness does not
      -- (a real event loop does, synchronously for an API move).
      vim.cmd("doautocmd CursorMoved")
    end)
    vim.wait(100)
    assert.equal(1, cursor_line(buf2))

    assert.truthy(vim.wait(10000, function()
      return seen2.count == 1
    end, 10))
    assert.equal(1, cursor_line(buf2), "the user's position is kept")
  end)
end)
