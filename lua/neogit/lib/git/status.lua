local Path = require("neogit.lib.path")
local git = require("neogit.lib.git")
local util = require("neogit.lib.util")
local Collection = require("neogit.lib.collection")
local GitResult = require("neogit.lib.git.result")
local logger = require("neogit.logger")
local lg2_index = require("neogit.lib.git.libgit2.index")
local lg2_status = require("neogit.lib.git.libgit2.status")

---@class NeogitGitStatus
local M = {}

---@class StatusItem
---@field mode string
---@field diff Diff
---@field stats { additions: number, deletions: number }|nil Per-file +N/-M line counts, computed in-process by the libgit2 status pass (unstaged items: worktree diff; staged items: cached diff); nil for untracked/unmerged or when status.file_line_counts is off
---@field absolute_path string
---@field original_name string|nil
---@field file_mode {head: number, index: number, worktree: number}|nil
---@field submodule SubmoduleStatus|nil
---@field name string
---@field first number
---@field last number
---@field oid string|nil optional object id
---@field commit CommitLogEntry|nil optional object id
---@field folded boolean|nil
---@field hunks Hunk[]|nil

---@class SubmoduleStatus
---@field commit_changed boolean C
---@field has_tracked_changes boolean M
---@field has_untracked_changes boolean U

---@return StatusItem
local function update_file(section, cwd, file, mode, name, original_name, file_mode, submodule)
  local absolute_path = Path:new(cwd, name):absolute()

  local item = { --[[@class StatusItem]]
    mode = mode,
    name = name,
    original_name = original_name,
    absolute_path = absolute_path,
    file_mode = file_mode,
    submodule = submodule,
  }

  if file and rawget(file, "diff") then
    item.diff = file.diff
  else
    git.diff.build(section, item)
  end

  return item
end

local function item_collection(state, section, filter)
  local items = state[section].items or {}
  for _, item in ipairs(items) do
    if filter:accepts(section, item.name) then
      logger.debug(("[STATUS] Invalidating cached diff for: %s"):format(item.name))
      item.diff = nil
      git.diff.build(section, item)
    end
  end

  return Collection.new(items):key_by("name")
end

-- index writes always return a GitResult, so callers never need to know how
-- an operation was served.

---@param files string[]
---@return GitResult
function M.stage(files)
  return git.index.add(files)
end

---@return GitResult
function M.stage_modified()
  return lg2_index.stage_modified() or GitResult.unavailable("stage modified")
end

---@return GitResult
function M.stage_untracked()
  -- Paths are collected BEFORE dispatching: staging can invalidate the repo
  -- state, so the untracked item list must be snapshotted first.
  -- Raw (unescaped) paths are required: every executor here is shell-free
  -- (libuv spawn argv / libgit2 FFI), so fnameescape'd strings with literal
  -- backslashes would no longer match the files on disk.
  local paths = util.map(git.repo.state.untracked.items, function(item)
    return item.name
  end)

  return git.index.add(paths)
end

---@return GitResult
function M.stage_all()
  return lg2_index.stage_all() or GitResult.unavailable("stage all")
end

---@param files string[]
---@return GitResult
function M.unstage(files)
  return git.index.reset(files)
end

---@return GitResult
function M.unstage_all()
  return lg2_index.reset_all() or GitResult.unavailable("unstage all")
end

---@return boolean
function M.is_dirty()
  return M.anything_unstaged() or M.anything_staged()
end

---@return boolean
function M.anything_staged()
  -- nil (repository could not be opened) reads as "nothing staged" - the
  -- same answer a failed `git status` gave.
  return lg2_status.anything_staged() == true
end

---@return boolean
function M.anything_unstaged()
  return lg2_status.anything_unstaged() == true
end

-- All two-character porcelain status codes that denote an unmerged (conflicted)
-- entry. During a rebase or a merge a conflict is not always "UU" -- an add/add
-- conflict is "AA", a delete/delete is "DD", etc.
local UNMERGED_MODES = { "UU", "AA", "DU", "UD", "AU", "UA", "DD" }

---@param mode string a StatusItem `mode` (two-character porcelain status code)
---@return boolean whether the mode denotes an unmerged/conflicted entry
function M.is_unmerged(mode)
  return vim.tbl_contains(UNMERGED_MODES, mode)
end

---@return boolean
function M.any_unmerged()
  return vim.iter(git.repo.state.unstaged.items):any(function(item)
    return M.is_unmerged(item.mode)
  end) or #git.cli["ls-files"].unmerged.call().stdout > 0
end

M.register = function(meta)
  meta.update_status = lg2_status.update_status
end

-- Shared with the libgit2 status pass (lib/git/libgit2/status.lua); not public API.
M.internal = {
  update_file = update_file,
  item_collection = item_collection,
}

return M
