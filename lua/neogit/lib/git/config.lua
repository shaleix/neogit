local git = require("neogit.lib.git")
local logger = require("neogit.logger")
local lg2_config = require("neogit.lib.git.libgit2.config")

---@class NeogitGitConfig
local M = {}

---@class ConfigEntry
---@field value string
---@field name string
---@field scope string Global/System/Local
local ConfigEntry = {}
ConfigEntry.__index = ConfigEntry

---@param name string
---@return ConfigEntry
function ConfigEntry.new(name, value, scope)
  return setmetatable({
    name = name,
    value = value or "",
    scope = scope,
  }, ConfigEntry)
end

---@return string
function ConfigEntry:type()
  if self.value == "true" or self.value == "false" then
    return "boolean"
  elseif tonumber(self.value) then
    return "number"
  else
    return "string"
  end
end

---@return boolean
function ConfigEntry:is_set()
  return self.value ~= ""
end

---@return boolean
function ConfigEntry:is_unset()
  return not self:is_set()
end

---@return boolean|number|string|nil
function ConfigEntry:read()
  if self:is_unset() then
    return nil
  end

  if self:type() == "boolean" then
    return self.value == "true"
  elseif self:type() == "number" then
    return tonumber(self.value)
  else
    return self.value
  end
end

---@return nil
function ConfigEntry:update(value)
  if not value or value == "" then
    if self:is_set() then
      M.unset(self.name)
    end
  else
    M.set(self.name, value)
  end
end

---@return self
function ConfigEntry:refresh()
  if self.scope == "local" then
    self.value = M.get_local(self.name).value
  elseif self.scope == "global" then
    self.value = M.get_global(self.name).value
  end

  return self
end

---@type table<string, ConfigEntry>
local config_cache = {}
local cache_key = nil

---The cache belongs to one repository's config file: identified by that
---file's path and rebuilt when it changes. Nanosecond mtime, not seconds:
---with seconds, two repositories whose config files were written in the
---same second (or a write in the second the cache was built) read each
---other's values.
local function make_cache_key()
  local path = git.repo:git_path("config"):absolute()
  local stat = vim.uv.fs_stat(path)
  if stat then
    return ("%s:%d.%d:%d"):format(path, stat.mtime.sec, stat.mtime.nsec, stat.size)
  end
end

local function build_config()
  local result = {}

  -- nil (repository cannot be opened) = no local config, the same as a
  -- failed `git config --list --local`.
  for key, value in pairs(lg2_config.local_entries() or {}) do
    result[key] = ConfigEntry.new(key, value, "local")
  end

  return result
end

local function config()
  if not cache_key or cache_key ~= make_cache_key() then
    logger.debug("[Config] Rebuilding git config_cache")
    cache_key = make_cache_key()
    config_cache = build_config()
  end

  return config_cache
end

---@return ConfigEntry
function M.get(key)
  if M.get_local(key):is_set() then
    return M.get_local(key)
  elseif M.get_global(key):is_set() then
    return M.get_global(key)
  else
    return ConfigEntry.new(key, "", "local")
  end
end

---@return ConfigEntry
function M.get_global(key)
  -- nil value = the key is unset (or no repository is open).
  return ConfigEntry.new(key, lg2_config.get_global(key), "global")
end

---@return ConfigEntry
function M.get_local(key)
  return config()[key:lower()] or ConfigEntry.new(key, "", "local")
end

function M.get_matching(pattern)
  local matches = {}
  for key, value in pairs(config()) do
    if key:match(pattern) then
      matches[key] = value
    end
  end

  return matches
end

---Returns all values set for a multi-valued key (e.g. remote.<name>.fetch).
---@param key string
---@return string[]
function M.get_all_values(key)
  return git.cli.config.get_all(key).call({ ignore_error = true }).stdout
end

function M.set(key, value)
  cache_key = nil

  if not value or value == "" then
    M.unset(key)
  else
    git.cli.config.set(key, value).call()
  end
end

function M.unset(key)
  -- Unsetting a value that isn't set results in an error.
  if not M.get(key):is_set() then
    return
  end

  cache_key = nil
  git.cli.config.unset(key).call { ignore_error = true }
end

return M
