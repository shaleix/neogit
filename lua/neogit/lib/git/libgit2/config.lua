-- libgit2 implementation of git.config reads: the local-config cache build
-- (`git config --list --local`) and merged/global lookups
-- (`git config --get`), in-process.
local ffi = require("ffi")
local git2 = require("neogit.lib.git2")

local M = {}

local function worktree_root()
  return require("neogit.lib.git").repo.worktree_root
end

---`git config --get` prints the value and strips the final line terminator,
---so the CLI-facing value of `key = value\n` is `value`. libgit2's
---get_string/entries return the stored value verbatim, trailing newline
---included (`git branch --edit-description` stores the editor buffer as-is).
---Values that keep the newline break callers that render one line per value
---(nvim_buf_set_lines rejects embedded newlines), so these lookups strip it
---to match git's output. git strips exactly one trailing newline.
---@param value? string
---@return string?
local function cli_strip_trailing_newline(value)
  if value == nil then
    return nil
  end
  return (value:gsub("\n$", ""))
end

---Entries of the LOCAL config only (matches `git config --list --local`),
---lowercased key -> value ("" for valueless entries). Returns nil when the
---repository cannot be opened or its config is unreadable.
---@return table<string, string>?
function M.local_entries()
  return git2.with_repo(worktree_root(), function(repo)
    local merged = repo:config()
    if not merged then
      return nil
    end

    -- GIT_CONFIG_LEVEL.LOCAL (5); the overlay fixes the 1.8+ enum insertion
    local local_cfg = merged:open_level(5)
    if not local_cfg then
      return nil
    end

    -- Walk the iterator by hand rather than through the vendored
    -- Config:entries(): that wrapper calls ffi.string() on every value, and
    -- a bare section key ("[core]\n\tbare") has a NULL one. A NULL pointer
    -- is TRUTHY here yet compares equal to nil, and ffi.string(NULL) is
    -- fatal - the nil comparison is the only safe test.
    --
    -- The entries belong to the iterator (git_config_iterator_free releases
    -- them): freeing one by hand corrupts the iterator and crashes the
    -- process on the next git_config_next.
    local lg2 = git2.binding.libgit2()
    local iter = ffi.new("git_config_iterator*[1]")
    if lg2.C.git_config_iterator_new(iter, local_cfg.config) ~= 0 then
      return nil
    end

    local out = {}
    local entry = ffi.new("git_config_entry*[1]")
    while lg2.C.git_config_next(entry, iter[0]) == 0 do
      local value
      if entry[0].value ~= nil then
        value = ffi.string(entry[0].value)
      end
      out[ffi.string(entry[0].name):lower()] = cli_strip_trailing_newline(value) or ""
    end
    lg2.C.git_config_iterator_free(iter[0])

    return out
  end)
end

---Merged lookup matching `git config --get <key>` (repository config =
---local + global + system, local wins). This is the semantics of
---git.config.get_global, which does NOT pass --global.
---@param key string
---@return string? value
function M.merged_get(key)
  return git2.with_repo(worktree_root(), function(repo)
    local cfg = repo:config()
    if not cfg then
      return nil
    end

    local ok, value = pcall(function()
      return cfg:get_string(key)
    end)

    return ok and cli_strip_trailing_newline(value) or nil
  end)
end

---Global/system/XDG-only lookup (used when no repository context is
---available).
---@param key string
---@return string? value
function M.global_get(key)
  local git2mod = git2.binding.git2()

  local ok, value = pcall(function()
    local cfg = git2mod.Config.open_default()
    if not cfg then
      return nil
    end

    return cfg:get_string(key)
  end)

  if not ok then
    return nil
  end

  return cli_strip_trailing_newline(value)
end

---git.config.get_global: merged lookup mirroring `git config --get <key>`
---(local wins), with the global/system-only fallback when the merged config
---lacks the key. nil = the key is unset.
---@param key string
---@return string? value
function M.get_global(key)
  local value = M.merged_get(key)
  if value == nil then
    value = M.global_get(key)
  end

  return value
end

return M
