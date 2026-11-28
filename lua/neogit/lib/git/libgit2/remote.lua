-- libgit2 implementation of git.remote.list (in-process; the module
-- memoizes the result per process).
local git2 = require("neogit.lib.git2")
local logger = require("neogit.logger")

local M = {}

local function worktree_root()
  return require("neogit.lib.git").repo.worktree_root
end

---Returns nil when the repository cannot be opened or remote_list fails
---(logged) - git.remote.list then reads as "no remotes".
---@return string[]?
function M.list()
  return git2.with_repo(worktree_root(), function(repo)
    local list, err = repo:remote_list()
    if not list then
      logger.error(("[LG2:REMOTE]: remote_list failed: %s"):format(git2.git_result(err, "").message))
      return nil
    end

    return list
  end)
end

return M
