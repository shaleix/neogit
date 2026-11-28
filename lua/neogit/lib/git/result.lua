---Result of a git operation.
---
---CLI-executed operations (wrapping ProcessResult) and libgit2 ones (mapping
---GIT_ERROR codes) both produce this, so callers can check outcomes without
---depending on how the operation was served.
---@class GitResult
---@field ok boolean Convenience: true when code == 0.
---@field code integer Exit or error code; 0 means success.
---@field message string User-readable message (stderr summary or libgit2 error text).
local GitResult = {}
GitResult.__index = GitResult

---@param code integer
---@param message? string
---@return GitResult
function GitResult.new(code, message)
  return setmetatable({ ok = code == 0, code = code, message = message or "" }, GitResult)
end

---A failed result for a libgit2 operation that could not open the repository
---(the open failure itself is logged by git2.open_repo).
---@param what string the operation, for the message
---@return GitResult
function GitResult.unavailable(what)
  return GitResult.new(-1, ("libgit2: cannot open the repository (%s)"):format(what))
end

---Wrap a ProcessResult (CLI) into a GitResult.
---@param process_result ProcessResult
---@return GitResult
function GitResult.from_process(process_result)
  return GitResult.new(process_result.code, table.concat(process_result.stderr or {}, "\n"))
end

---@return boolean
function GitResult:success()
  return self.code == 0
end

---@return boolean
function GitResult:failure()
  return self.code ~= 0
end

return GitResult
