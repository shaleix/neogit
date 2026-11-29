-- E2E harness: drives a real headless Neovim child process over RPC.
-- Lua port of spec/support/neovim_client.rb (the rspec E2E suite).
--
-- Mechanism notes (validated against the ruby client on nvim 0.12):
--   - The child is spawned with `--embed --clean --headless`; no
--     `nvim_ui_attach` is needed: a `:redraw` paints the internal grid,
--     which `screenstring()` then reads back cell by cell.
--   - `keys()` feeds one `nvim_input()` per key, reassembling `<...>`
--     sequences, and waits ~100ms between keys (rspec timing).
--   - Row conventions are ported verbatim from the ruby harness:
--     `screen()` returns 1-based rows, but `move_to_line()` targets
--     `row - 1` in buffer coordinates (the ruby `each_with_index`
--     0-based quirk), and spec expectations that read `nvim.screen[n]`
--     in rspec must use row `n + 1` here.
--   - A child that stops answering (its main thread blocked inside some
--     synchronous call) must not hang the suite: every request goes
--     through ChildNvim:request(), guarded by a watchdog in another
--     process (see below for why it has to be another process).
local util = require("tests.util.util")

local ChildNvim = {}
ChildNvim.__index = ChildNvim

local function child_command()
  return { "nvim", "--embed", "--clean", "--headless" }
end

-- The watchdog. A parent blocked in rpcrequest runs no timers and no
-- callbacks (measured on nvim 0.12: a vim.defer_fn due in 300ms did not
-- fire during a 19s wait), so nothing in this process can cut a stuck
-- request short. A separate process can: it kills the child unless it is
-- re-armed through stdin at least every `watchdog_timeout_s` seconds,
-- which a timer here does for as long as this event loop runs. The loop
-- does not run while blocked in a request, so a request that takes longer
-- than the deadline is cut off too - and with the child gone the pending
-- request fails at once ("channel closed by the peer") instead of hanging.
-- `quit` on stdin disarms it; stdin closing without it (this process died)
-- kills the child.
ChildNvim.watchdog_timeout_s = 30
local WATCHDOG_SCRIPT = [[
while IFS= read -r -t %d line; do
  [ "$line" = "quit" ] && exit 0
done
kill -KILL "$1" 2>/dev/null
]]

local function runtime_dependency_dirs()
  local deps = {}
  local tmp = util.project_dir .. "/tmp"
  assert(vim.fn.isdirectory(tmp) == 1, "missing tmp/ runtime dependencies")
  for _, name in ipairs(vim.fn.readdir(tmp)) do
    local path = tmp .. "/" .. name
    if vim.fn.isdirectory(path) == 1 then
      deps[#deps + 1] = path
    end
  end
  assert(
    #deps > 0,
    "no runtime dependencies under tmp/ - clone plenary/telescope/diffview first (see .github/workflows/test.yml)"
  )
  return deps
end

function ChildNvim.new()
  return setmetatable({
    chan = nil,
    debug = os.getenv("NEOGIT_E2E_PRINT") ~= nil,
    watchdog = nil,
    watchdog_timer = nil,
    -- set once a request ran into the watchdog deadline
    stopped_by_watchdog = false,
    -- per-instance override of ChildNvim.watchdog_timeout_s
    watchdog_timeout_s = nil,
  }, ChildNvim)
end

---Start the watchdog for the child on `self.chan` and the timer that keeps
---re-arming it.
function ChildNvim:_start_watchdog()
  local timeout = self.watchdog_timeout_s or ChildNvim.watchdog_timeout_s
  local pid = vim.fn.jobpid(self.chan)
  if not pid or pid <= 0 then
    return
  end

  local job = vim.fn.jobstart(
    { "bash", "-c", WATCHDOG_SCRIPT:format(timeout), "neogit-test-watchdog", tostring(pid) },
    { stdin = "pipe" }
  )
  if not job or job <= 0 then
    return
  end
  self.watchdog = job

  local timer = assert(vim.uv.new_timer())
  self.watchdog_timer = timer
  timer:start(
    0,
    math.floor(timeout * 1000 / 3),
    vim.schedule_wrap(function()
      if self.watchdog then
        pcall(vim.api.nvim_chan_send, self.watchdog, "\n")
      end
    end)
  )
end

---Disarm the watchdog: it must not outlive the child it was guarding (the
---pid could be reused).
function ChildNvim:_stop_watchdog()
  if self.watchdog_timer then
    self.watchdog_timer:stop()
    self.watchdog_timer:close()
    self.watchdog_timer = nil
  end

  local job = self.watchdog
  self.watchdog = nil
  if job then
    pcall(vim.api.nvim_chan_send, job, "quit\n")
    pcall(vim.fn.chanclose, job, "stdin")
  end
end

---Spawn the child, wire runtimepath + neogit, and open the status buffer.
---@param workdir string cwd for the child (a git repository)
---@param config table? neogit config table (rspec passes a Lua snippet)
---@param before_open string? Lua run in the child after setup and before the status open (to instrument the open itself)
function ChildNvim:setup(workdir, config, before_open)
  config = config or {}

  self.chan = vim.fn.jobstart(child_command(), { rpc = true, cwd = workdir })
  assert(self.chan and self.chan > 0, "failed to spawn child nvim")
  self:_start_watchdog()

  for _, dep in ipairs(runtime_dependency_dirs()) do
    self:lua(("vim.opt.runtimepath:prepend('%s')"):format(dep))
  end
  self:lua(("vim.opt.runtimepath:prepend('%s')"):format(util.project_dir))

  self:exec_lua(
    [[
      local config = ...
      require("plenary")
      require("diffview").setup()
      require("neogit").setup(config)
    ]],
    config
  )
  if before_open then
    self:lua(before_open)
  end
  self:lua("require('neogit').open()")

  vim.wait(100) -- "Seems to be about right" (rspec)
  self:assert_alive()

  return self
end

---Close the child. Nothing here waits on an answer: after a failed test the
---child may be exactly the kind that no longer answers, and the teardown of
---a failed test must not be what hangs the suite. `qa!` is notified, the
---child gets two seconds to leave on its own, then it is stopped.
function ChildNvim:teardown()
  if self.chan then
    self:_stop_watchdog()

    pcall(vim.rpcnotify, self.chan, "nvim_command", "qa!")
    if vim.fn.jobwait({ self.chan }, 2000)[1] == -1 then
      pcall(vim.fn.jobstop, self.chan)
      vim.fn.jobwait({ self.chan }, 5000)
    end
    self.chan = nil
  end
end

-- rpc wrappers ---------------------------------------------------------------

---A request to the child that cannot hang the suite. Fails when the child
---stops answering: the watchdog kills it after the deadline, which fails the
---pending request with "channel closed"; the message says which it was.
---@param method string nvim API method
---@param args table
---@return any
---@return ... the API call's results
function ChildNvim:request(method, args)
  local started = vim.uv.hrtime()
  local ok, result = pcall(vim.fn.rpcrequest, self.chan, method, unpack(args))

  if not ok then
    local waited = (vim.uv.hrtime() - started) / 1e9
    local timeout = self.watchdog_timeout_s or ChildNvim.watchdog_timeout_s
    local why
    if self.stopped_by_watchdog or waited >= timeout * 0.9 then
      self.stopped_by_watchdog = true
      why = ("it stopped answering for %ss and the harness watchdog stopped it"):format(timeout)
    else
      why = "its channel closed"
    end
    error(("child nvim: %s while handling %s (%s)"):format(why, method, tostring(result)), 3)
  end

  return result
end

function ChildNvim:exec_lua(code, arg)
  return self:request("nvim_exec_lua", { code, { arg or {} } })
end

function ChildNvim:lua(code)
  return self:exec_lua(code)
end

function ChildNvim:fn(function_name, args)
  return self:request("nvim_call_function", { function_name, args or {} })
end

function ChildNvim:eval(expr)
  return self:request("nvim_eval", { expr })
end

function ChildNvim:cmd(command)
  local output = self:request("nvim_command_output", { command })
  return vim.split(output, "\n", { plain = true })
end

-- harness operations ---------------------------------------------------------

---Wait until a Lua expression evaluates truthy in the child.
---
---Use this between a key that starts an asynchronous transition and the keys
---that depend on it: keys() only paces input (100ms per key), so without a
---wait the next keys land on whatever window happens to be focused - under
---load that is the popup, not the prompt that is still opening.
---@param lua_expr string expression evaluated in the child, as `return <expr>`
---@param timeout? integer ms (default 3000)
---@return boolean true once the expression became truthy, false on timeout
function ChildNvim:wait_until(lua_expr, timeout)
  return vim.wait(timeout or 3000, function()
    -- The expression may raise while the child is mid-transition: that is
    -- "not ready yet", not a test error.
    local ok, value = pcall(self.exec_lua, self, "return " .. lua_expr, {})
    return ok and value and true or false
  end, 25) == true
end

---Wait until neogit's selection prompt is open and focused (the telescope
---picker, which the E2E runtimepath always provides).
---@param timeout? integer ms (default 3000)
---@return boolean
function ChildNvim:wait_for_finder(timeout)
  return self:wait_until(
    [[vim.api.nvim_get_mode().mode == "i" and vim.bo.filetype == "TelescopePrompt"]],
    timeout
  )
end

function ChildNvim:refresh()
  self:lua("require('neogit.buffers.status').instance():dispatch_refresh()")
  -- rspec parity: dispatch_refresh is async/debounced, and the ruby
  -- harness's slow per-cell screen capture gave it ~200ms to settle
  -- before the next interaction. Make that delay explicit here.
  vim.wait(250)
end

---Capture the painted grid. One round-trip (rspec issues one screenstring
---rpc per cell; same result).
function ChildNvim:screen()
  return self:exec_lua([[
    vim.cmd("redraw")
    local rows = {}
    for line = 1, vim.o.lines do
      local cells = {}
      for column = 1, vim.o.columns do
        cells[column] = vim.fn.screenstring(line, column)
      end
      rows[line] = table.concat(cells)
    end
    return rows
  ]])
end

function ChildNvim:print_screen()
  print(("CURSOR %d,%d"):format(self:fn("screenrow", {}), self:fn("screencol", {})))
  for i, line in ipairs(self:screen()) do
    print(("%2d|%s"):format(i, line))
  end
end

---Move the cursor to the screen line containing `line` (optionally only
---after a line containing `after`). Ports the ruby 0-based cursor quirk,
---which lands on buffer line `screen_row - 1` (exactly right on this
---fork, where the banner occupies the first screen row). Retries the
---scan briefly when nothing matches, standing in for the settle time
---the slow ruby screen capture provided.
function ChildNvim:move_to_line(line, after)
  if type(line) == "number" then
    self:lua(("vim.api.nvim_win_set_cursor(0, {%d, 0})"):format(line))
    return
  end

  for _ = 1, 5 do
    local preceding_found = after == nil
    for idx, content in ipairs(self:screen()) do
      if not preceding_found and content:find(after, 1, true) then
        preceding_found = true
      end
      if preceding_found and content:find(line, 1, true) then
        self:lua(("vim.api.nvim_win_set_cursor(0, {%d, 0})"):format(idx - 1))
        return
      end
    end
    vim.wait(100)
  end
end

function ChildNvim:errors()
  local found = {}
  for _, line in ipairs(self:cmd("messages")) do
    if line:match("^E%d+: ") or line:find("The coroutine failed with this message", 1, true) then
      found[#found + 1] = vim.trim(line)
    end
  end
  return found
end

function ChildNvim:filetype()
  return self:eval("&filetype")
end

function ChildNvim:assert_alive()
  if self:eval("1 + 2") ~= 3 then
    error("Neovim instance is not alive!")
  end
end

---Stub vim.fn.input to return queued answers instead of blocking.
function ChildNvim:input(...)
  self:exec_lua(
    [[
      local inputs = ...
      vim.fn.input = function()
        return table.remove(inputs, 1)
      end
    ]],
    { ... }
  )
end

function ChildNvim:confirm(state)
  -- The stub only intercepts vim.fn.confirm, so also route neogit's confirm
  -- through it (confirm.use_vim); the Confirm Dialog would otherwise block
  -- on real key input in the headless child. Dialog behavior itself is
  -- covered by specs/specs/neogit/lib/confirm_spec.lua.
  self:exec_lua(([[
    vim.fn.confirm = function() return %d end
    require("neogit.config").values.confirm.use_vim = true
  ]]):format(state and 1 or 0))
end

---Feed keys, one nvim_input() call per key, `<...>` sequences kept whole.
function ChildNvim:keys(keys)
  local i = 1
  while i <= #keys do
    local key = keys:sub(i, i)
    i = i + 1
    if key == "<" then
      while i <= #keys and key:sub(-1) ~= ">" do
        key = key .. keys:sub(i, i)
        i = i + 1
      end
    end

    local ok, consumed = pcall(self.request, self, "nvim_input", { key })
    if not ok or consumed == nil then
      self:assert_alive()
      error(ok and ("failed to write key to neovim: " .. key) or consumed, 0)
    end

    if self.debug then
      self:print_screen()
    end
    vim.wait(100)
  end
end

return ChildNvim
