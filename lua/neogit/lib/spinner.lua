-- The spinner every neogit loading indicator shows: one frame set, one
-- interval. `frame()` reads the clock, so an indicator keeps no frame state
-- of its own - it redraws at the interval for as long as it has something
-- to wait for, and stops.
local M = {}

M.FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
M.INTERVAL = 90

---The frame to show right now.
---@return string
function M.frame()
  local tick = math.floor(vim.uv.hrtime() / (M.INTERVAL * 1e6))
  return M.FRAMES[(tick % #M.FRAMES) + 1]
end

return M
