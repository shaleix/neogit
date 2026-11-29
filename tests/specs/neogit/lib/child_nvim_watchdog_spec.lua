-- The E2E harness must not be able to hang the suite (tests/util/child_nvim.lua):
-- a child that stops answering is stopped by the watchdog, the pending
-- request fails with a message saying so, and even the teardown of such a
-- child returns.
local child_nvim = require("tests.util.child_nvim")
local e2e = require("tests.util.e2e")

local QUIET = { filewatcher = { enabled = false }, auto_fetch = { enabled = false } }

describe("E2E harness watchdog", function()
  local nvim

  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  it("fails a request to a child that stopped answering, instead of hanging", function()
    nvim = child_nvim.new()
    nvim.watchdog_timeout_s = 2
    nvim:setup(e2e.repo(), QUIET)

    -- The child blocks its main thread: nothing it is asked from now on is
    -- answered, and a parent waiting for an answer runs nothing itself.
    nvim:lua("vim.defer_fn(function() vim.uv.sleep(60000) end, 50)")
    vim.wait(500)

    local started = vim.uv.hrtime()
    local ok, err = pcall(nvim.eval, nvim, "1 + 1")
    local waited = (vim.uv.hrtime() - started) / 1e9

    assert.falsy(ok, "the request must fail")
    assert.truthy(tostring(err):find("watchdog", 1, true), err)
    assert.truthy(
      tostring(err):find("nvim_eval", 1, true),
      "the message names the request: " .. tostring(err)
    )
    assert.truthy(
      waited < 20,
      ("the watchdog must cut the wait short, the request took %.1fs"):format(waited)
    )

    -- Every later request fails at once, and still says why.
    local later = vim.uv.hrtime()
    local ok2, err2 = pcall(nvim.eval, nvim, "1 + 1")
    assert.falsy(ok2)
    assert.truthy(tostring(err2):find("watchdog", 1, true), err2)
    assert.truthy((vim.uv.hrtime() - later) / 1e9 < 5, "a dead child is not waited for again")

    -- Tearing down the dead child returns promptly.
    local teardown_at = vim.uv.hrtime()
    nvim:teardown()
    assert.truthy((vim.uv.hrtime() - teardown_at) / 1e9 < 15, "teardown must not wait on a dead child")
  end)

  it("keeps a child that keeps answering, and disarms on teardown", function()
    nvim = child_nvim.new()
    nvim.watchdog_timeout_s = 2
    nvim:setup(e2e.repo(), QUIET)
    local watchdog = nvim.watchdog
    assert.truthy(watchdog and watchdog > 0, "the watchdog must be running")

    -- Outlive the deadline with the event loop running: the timer re-arms.
    vim.wait(3200)
    assert.equals(3, nvim:eval("1 + 2"))
    assert.falsy(nvim.stopped_by_watchdog)

    nvim:teardown()
    nvim = nil
    -- The watchdog left on its own (0), or had already been reaped (-3) -
    -- in neither case did it need to kill anything.
    local exit = vim.fn.jobwait({ watchdog }, 3000)[1]
    assert.truthy(exit == 0 or exit == -3, "watchdog exit code: " .. tostring(exit))
  end)
end)
