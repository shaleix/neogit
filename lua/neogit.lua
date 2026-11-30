local M = {}

local did_setup = false

---Setup neogit
---@param opts NeogitConfig
function M.setup(opts)
  if vim.fn.has("nvim-0.10") ~= 1 then
    vim.notify("Neogit HEAD requires at least NVIM 0.10 - Pin to tag 'v0.0.1' for NVIM 0.9.x")
    return
  end

  local config = require("neogit.config")
  local signs = require("neogit.lib.signs")
  local autocmds = require("neogit.autocmds")
  local hl = require("neogit.lib.hl")
  local state = require("neogit.lib.state")
  local logger = require("neogit.logger")

  if did_setup then
    logger.debug("Already did setup!")
    return
  end
  did_setup = true

  M.autocmd_group = vim.api.nvim_create_augroup("Neogit", { clear = false })

  M.status = require("neogit.buffers.status")

  M.dispatch_reset = function()
    local instance = M.status.instance()
    if instance then
      instance:dispatch_reset()
    end
  end

  M.refresh = function()
    local instance = M.status.instance()
    if instance then
      instance:refresh()
    end
  end

  M.reset = function()
    local instance = M.status.instance()
    if instance then
      instance:reset()
    end
  end

  M.dispatch_refresh = function()
    local instance = M.status.instance()
    if instance then
      instance:dispatch_refresh()
    end
  end

  M.close = function()
    local instance = M.status.instance()
    if instance then
      instance:close()
    end
  end

  M.lib = require("neogit.lib")
  M.cli = M.lib.git.cli
  M.popups = require("neogit.popups")
  M.config = config
  M.notification = require("neogit.lib.notification")

  config.setup(opts)
  hl.setup(config.values)
  signs.setup(config.values)
  state.setup(config.values)
  autocmds.setup()

  -- Warm the libgit2 binding in the background: the first status refresh
  -- otherwise pays ~100ms loading the shared library (ffi.load +
  -- git_libgit2_init) right when the user is watching. Doing it shortly
  -- after setup keeps that cost out of the first-open latency for anyone
  -- who opens neogit a moment later.
  vim.defer_fn(function()
    require("neogit.lib.git2").probe()
  end, 1000)
end

local function construct_opts(opts)
  opts = opts or {}

  if opts.cwd and not opts.no_expand then
    opts.cwd = vim.fn.expand(opts.cwd)
  end

  if not opts.cwd then
    local git = require("neogit.lib.git")
    opts.cwd = git.cli.worktree_root(".")

    if opts.cwd == "" then
      opts.cwd = vim.uv.cwd()
    end
  end

  return opts
end

local function open_popup(name)
  local has_pop, popup = pcall(require, "neogit.popups." .. name)
  if not has_pop then
    M.notification.error(("Invalid popup %q"):format(name))
  else
    popup.create {}
  end
end

---Repository Discovery for an open path, offering to initialize the
---repository when there is none. Runs before anything opens (ADR-0006,
---.wayfinder/adr/0006): discovery is in-process, so there is nothing to
---wait for.
---@param dir string
---@return boolean inside false when there is no repository and the user declined to create one
local function ensure_repository(dir)
  local git = require("neogit.lib.git")

  if git.cli.is_inside_worktree(dir) then
    return true
  end

  local input = require("neogit.lib.input")
  if not input.get_permission(("Initialize repository in %s?"):format(dir)) then
    M.notification.error("The current working directory is not a git repository")
    return false
  end

  git.init.create(dir)
  -- The "not a repository" answer is cached; drop it so the repository
  -- that now exists is the one discovered from here on.
  git.cli.invalidate_repo_info(dir)

  return true
end

local function open_status_buffer(opts)
  local status = require("neogit.buffers.status")
  local config = require("neogit.config")
  local Repo = require("neogit.lib.git.repository")

  -- Double-open guard: a second :Neogit while this buffer is visible only
  -- focuses it, then refreshes.
  local existing = status.instance(opts.cwd)
  if existing and existing.buffer and existing.buffer:is_visible() then
    existing:open(opts.kind)
    existing:dispatch_refresh()
    return
  end

  if not ensure_repository(opts.cwd) then
    return
  end

  local repo = Repo.instance(opts.cwd, { autorefresh = false })
  local instance = status.new(config.values, repo.worktree_root, opts.cwd)

  if repo._refreshed then
    -- Closed and opened again: the previous state is on hand, so the window
    -- shows that right away and the refresh runs behind it. Holding the
    -- window back for a wave that only repeats what is a moment old is what
    -- made re-opening as slow as a first open.
    -- Queued first, window second: the refresh is pending from the first
    -- frame, so the Head Line opens on its spinner, never on last wave's
    -- divergence mark.
    instance:dispatch_refresh()
    instance:open(opts.kind)
    return
  end

  -- Cold open: the first refresh wave starts before the window (ADR-0006).
  -- An in-process wave settles right here on this line, and the window
  -- opens straight onto its content. One with a git process still running
  -- goes on behind the window, on the loading placeholder until the
  -- Progressive Reveal gate opens.
  -- Between these two calls "no buffer" means "the window is not made yet":
  -- a wave settling in there reports once the window exists (see the
  -- refresh callback). Afterwards it means "closed again", and a wave that
  -- settles then reports right away.
  instance._open_pending = true
  instance:refresh(nil, "open")
  instance:open(opts.kind)
  instance._open_pending = false
end

---@alias Popup
---| "bisect"
---| "branch"
---| "branch_config"
---| "cherry_pick"
---| "commit"
---| "diff"
---| "fetch"
---| "help"
---| "ignore"
---| "log"
---| "merge"
---| "pull"
---| "push"
---| "rebase"
---| "remote"
---| "remote_config"
---| "reset"
---| "revert"
---| "stash"
---| "tag"
---| "worktree"

---@class OpenOpts
---@field cwd string|nil
---@field [1] Popup|nil
---@field kind string|nil
---@field no_expand boolean|nil

---@param opts OpenOpts|nil
function M.open(opts)
  if not did_setup then
    M.setup {}
  end

  opts = opts or {}

  -- libgit2 is required: refuse to open rather than showing a status buffer
  -- whose refresh can never complete.
  local unavailable = require("neogit.lib.git2").unavailable_message()
  if unavailable then
    M.notification.error(unavailable)
    return
  end

  local git = require("neogit.lib.git")

  if opts[1] ~= nil then
    -- Popup path: repository discovery (and the init-repo interaction)
    -- happen before anything opens.
    opts = construct_opts(opts)

    if not ensure_repository(opts.cwd) then
      return
    end

    local a = require("neogit.lib.async")
    local cb = function()
      open_popup(opts[1])
    end

    a.void(function()
      git.repo:dispatch_refresh { source = "popup", callback = cb }
    end)()
  else
    -- Status path: cwd is whatever the caller gave (expanded) or the
    -- editor cwd.
    if opts.cwd and not opts.no_expand then
      opts.cwd = vim.fn.expand(opts.cwd)
    end

    if not opts.cwd then
      opts.cwd = vim.uv.cwd()
    end

    open_status_buffer(opts)
  end
end

-- This can be used to create bindable functions for custom keybindings:
--   local neogit = require("neogit")
--   vim.keymap.set('n', '<leader>gcc', neogit.action('commit', 'commit', { '--verbose', '--all' }))
--
---@param popup  string Name of popup, as found in `lua/neogit/popups/*`
---@param action string Name of action for popup, found in `lua/neogit/popups/*/actions.lua`
---@param args   table? CLI arguments to pass to git command
---@return function
function M.action(popup, action, args)
  local util = require("neogit.lib.util")
  local git = require("neogit.lib.git")
  local a = require("neogit.lib.async")

  args = args or {}

  local internal_args = {
    graph = util.remove_item_from_table(args, "--graph"),
    color = util.remove_item_from_table(args, "--color"),
    decorate = util.remove_item_from_table(args, "--decorate"),
  }

  return function()
    local unavailable = require("neogit.lib.git2").unavailable_message()
    if unavailable then
      M.notification.error(unavailable)
      return
    end

    a.void(function()
      local ok, actions = pcall(require, "neogit.popups." .. popup .. ".actions")
      if ok then
        local fn = actions[action]
        if fn then
          local action = function()
            fn {
              close = function() end,
              state = { env = {} },
              get_arguments = function()
                return args
              end,
              get_internal_arguments = function()
                return internal_args
              end,
            }
          end

          git.repo:dispatch_refresh { source = "action", callback = action }
        else
          M.notification.error(
            string.format(
              "Invalid action %s for %s popup\nValid actions are: %s",
              action,
              popup,
              table.concat(vim.tbl_keys(actions), ", ")
            )
          )
        end
      else
        M.notification.error("Invalid popup: " .. popup)
      end
    end)()
  end
end

function M.complete(arglead)
  if arglead:find("^kind=") then
    return {
      "kind=replace",
      "kind=tab",
      "kind=split",
      "kind=split_above",
      "kind=split_above_all",
      "kind=split_below",
      "kind=split_below_all",
      "kind=vsplit",
      "kind=floating",
      "kind=auto",
    }
  end

  if arglead:find("^cwd=") then
    return {
      "cwd=" .. vim.uv.cwd(),
    }
  end

  return vim.tbl_filter(function(arg)
    return arg:match("^" .. arglead)
  end, {
    "kind=",
    "cwd=",
    "bisect",
    "branch",
    "branch_config",
    "cherry_pick",
    "commit",
    "diff",
    "fetch",
    "help",
    "ignore",
    "log",
    "merge",
    "pull",
    "push",
    "rebase",
    "remote",
    "remote_config",
    "reset",
    "revert",
    "stash",
    "tag",
    "worktree",
  })
end

function M.get_log_file_path()
  return vim.fn.stdpath("cache") .. "/neogit.log"
end

function M.get_config()
  return M.config.values
end

return M
