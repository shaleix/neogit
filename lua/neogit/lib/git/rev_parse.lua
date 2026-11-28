local git = require("neogit.lib.git")
local util = require("neogit.lib.util")
local lg2_rev_parse = require("neogit.lib.git.libgit2.rev_parse")

---@class NeogitGitRevParse
local M = {}

---@param oid string
---@return string|nil nil when the oid does not resolve
M.abbreviate_commit = util.memoize(function(oid)
  assert(oid, "Missing oid")

  if oid == "(initial)" then
    return "(initial)"
  end

  return lg2_rev_parse.abbreviate(oid)
end, { timeout = math.huge })

---Resolve a revspec to a full oid; nil when it does not resolve.
---@param rev string
---@return string|nil
function M.oid(rev)
  return lg2_rev_parse.oid(rev)
end

---@param rev string
---@return string|nil
function M.verify(rev)
  return git.cli["rev-parse"].verify.abbrev_ref
    .args(rev)
    .call({ hidden = true, ignore_error = true }).stdout[1]
end

---@param rev string
---@return string|nil
function M.full_name(rev)
  return git.cli["rev-parse"].verify.symbolic_full_name
    .args(rev)
    .call({ hidden = true, ignore_error = true }).stdout[1]
end

---@return string?
function M.parent_repo()
  return git.cli["rev-parse"].show_superproject_working_tree.call({ hidden = true, ignore_error = true }).stdout[1]
end

return M
