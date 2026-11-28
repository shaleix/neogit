local git = require("neogit.lib.git")
local input = require("neogit.lib.input")
local util = require("neogit.lib.util")
local config = require("neogit.config")
local event = require("neogit.lib.event")
local notification = require("neogit.lib.notification")
local lg2_stash = require("neogit.lib.git.libgit2.stash")

---@class NeogitGitStash
local M = {}

function M.list_refs()
  local result = git.cli.reflog.show.format("%h").args("stash").call { ignore_error = true }
  if result:failure() then
    return {}
  else
    return result.stdout
  end
end

---Surfaces a failed stash operation's stderr as an error notification:
---git's own wording is the only useful diagnosis (dirty-tree refusals etc),
---and nothing else in the pop/apply/drop paths reports it.
---@param result ProcessResult
local function notify_failure(result)
  local stderr = vim.tbl_filter(function(line)
    return line and line ~= ""
  end, result.stderr or {})
  notification.error(table.concat(stderr, "\n"))
end

---@param args string[]
---@param message string? custom stash message; nil/empty keeps git's default
function M.stash_all(args, message)
  if message and message ~= "" then
    args = vim.list_extend({ "-m", message }, args)
  end

  local result = git.cli.stash.push.files(".").arg_list(args).call()
  if result:failure() then
    notify_failure(result)
  end
  event.send("Stash", { success = result:success() })
end

---@param message string? custom stash message; nil/empty keeps git's default
function M.stash_index(message)
  -- `git stash staged` is not a command: staged-only stashing is
  -- `stash push --staged`
  local args = {}
  if message and message ~= "" then
    args = { "-m", message }
  end

  local result = git.cli.stash.push.staged.arg_list(args).call()
  if result:failure() then
    notify_failure(result)
  end
  event.send("Stash", { success = result:success() })
end

---@param message string? custom stash message; nil/empty keeps git's default
function M.stash_keep_index(message)
  -- needs the `push` subcommand: `git stash --keep-index .` is rejected
  local args = {}
  if message and message ~= "" then
    args = { "-m", message }
  end

  local result = git.cli.stash.push.keep_index.files(".").arg_list(args).call()
  if result:failure() then
    notify_failure(result)
  end
  event.send("Stash", { success = result:success() })
end

---@param args string[]
---@param files string[]
function M.push(args, files)
  local result = git.cli.stash.push.arg_list(args).files(unpack(files)).call()
  event.send("Stash", { success = result:success() })
end

function M.pop(stash)
  local result = git.cli.stash.apply.index.args(stash).call()

  if result:failure() then
    -- --index also restores the stashed index state; when the current index
    -- or worktree cannot take it, retry without it - getting the worktree
    -- changes back is what "pop" promised.
    result = git.cli.stash.apply.args(stash).call()
  end

  if result:success() then
    result = git.cli.stash.drop.args(stash).call()
  end

  if result:failure() then
    notify_failure(result)
  end

  event.send("Stash", { success = result:success() })
end

function M.apply(stash)
  local result = git.cli.stash.apply.index.args(stash).call()

  if result:failure() then
    result = git.cli.stash.apply.args(stash).call()
  end

  if result:failure() then
    notify_failure(result)
  end

  event.send("Stash", { success = result:success() })
end

function M.drop(stash)
  local result = git.cli.stash.drop.args(stash).call()

  if result:failure() then
    notify_failure(result)
  end

  event.send("Stash", { success = result:success() })
end

---@return string[] `stash@{N}: message` lines; empty with no stashes (or when the repository cannot be opened)
function M.list()
  return lg2_stash.list() or {}
end

function M.rename(stash)
  local current = git.log.message(stash)
  local message = input.get_user_input("rename", { prepend = current })
  if message then
    local oid = git.rev_parse.oid(stash)
    -- Resolve BEFORE the destructive drop and refuse to proceed without a
    -- valid oid: dropping first and failing in `stash store` afterwards
    -- would silently lose the stash.
    assert(oid and oid ~= "", ("could not resolve %s - refusing to drop it"):format(tostring(stash)))
    git.cli.stash.drop.args(stash).call()
    git.cli.stash.store.message(message).args(oid).call()
  end
end

---@class StashItem
---@field idx number string the id of the stash i.e. stash@{7}
---@field name string
---@field date string timestamp
---@field rel_date string relative timestamp
---@field message string the message associated with each stash.

function M.register(meta)
  meta.update_stashes = function(state)
    -- One git_stash_foreach pass, oids included at no extra cost. Empty
    -- when there are no stashes or the repository cannot be opened.
    local entries = lg2_stash.list_detailed() or {}

    state.stashes.items = util.map(entries, function(entry)
      ---@class StashItem
      local item = {
        idx = entry.idx,
        name = entry.name,
        message = entry.message,
        oid = entry.oid, -- concrete: rendering yankables must not spawn
      }

      -- Display-only extras stay lazy (each costs a git call, the status
      -- view never touches them).
      setmetatable(item, {
        __index = function(self, key)
          if key == "rel_date" then
            self.rel_date = git.cli.log
              .max_count(1)
              .format("%cr")
              .args(("stash@{%s}"):format(entry.idx))
              .call({ hidden = true }).stdout[1]

            return self.rel_date
          elseif key == "date" then
            self.date = git.cli.log
              .max_count(1)
              .format("%cd")
              .args("--date=format:" .. config.values.log_date_format)
              .args(("stash@{%s}"):format(entry.idx))
              .call({ hidden = true }).stdout[1]

            return self.date
          end
        end,
      })

      return item
    end)
  end
end

return M
