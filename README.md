<div align="center">
    <div>
        <div><img src="https://github.com/NeogitOrg/neogit/assets/7228095/7684545f-47b5-40e2-aedd-ccf56e0553f4" width="400px"/></div>
        <div><h1>Neogit</h1></div>
    </div>
    <table>
        <tr>
            <td>
                <strong>A git interface for <a href="https://neovim.io">Neovim</a>, inspired by <a href="https://magit.vc">Magit</a>.</strong>
            </td>
        </tr>
    </table>

  [![Lua](https://img.shields.io/badge/Lua-blue.svg?style=for-the-badge&logo=lua)](http://www.lua.org)
  [![Neovim](https://img.shields.io/badge/Neovim%200.10+-green.svg?style=for-the-badge&logo=neovim)](https://neovim.io)
  [![MIT](https://img.shields.io/badge/MIT-yellow.svg?style=for-the-badge)](https://opensource.org/licenses/MIT)
  <a href="https://dotfyle.com/plugins/NeogitOrg/neogit">
    <img src="https://dotfyle.com/plugins/NeogitOrg/neogit/shield?style=for-the-badge" />
  </a>
</div>


![preview](https://github.com/NeogitOrg/neogit/assets/7228095/d964cbb4-a557-4e97-ac5b-ea571a001f5c)


## Installation


Here's an example spec for [Lazy](https://github.com/folke/lazy.nvim), but you're free to use whichever plugin manager suits you.

```lua
{
  "NeogitOrg/neogit",
  lazy = true,
  dependencies = {
    -- Only one of these is needed.
    "sindrets/diffview.nvim",        -- optional
    "esmuellert/codediff.nvim",      -- optional

    -- For a custom log pager
    "m00qek/baleia.nvim",            -- optional

    -- Only one of these is needed.
    "nvim-telescope/telescope.nvim", -- optional
    "ibhagwan/fzf-lua",              -- optional
    "nvim-mini/mini.pick",           -- optional
    "folke/snacks.nvim",             -- optional


    -- AI commit-message generation ("m" in the commit popup): neogit has a
    -- built-in OpenAI-compatible client (see `ai_commit` below, no extra
    -- plugin needed); llm.nvim is an alternative LLM frontend (multi-provider
    -- / free models) with its own AI-Commit-Messages tool, and can be wired
    -- into neogit through `ai_commit.generator`.
    "Kurama622/llm.nvim",            -- optional

    -- File diff preview (`status.diff_preview`, see the example under
    -- Configuration): optional renderer for raw diff buffers. The `content`
    -- hook sets the preview buffer's filetype to "diff", and diffs.nvim
    -- attaches via that FileType event - see the note about
    -- `extra_filetypes` there.
    "barrettruth/diffs.nvim",        -- optional
  },
  cmd = "Neogit",
  keys = {
    { "<leader>gg", "<cmd>Neogit<cr>", desc = "Show Neogit UI" }
  }
}
```

## Requirements

- Neovim 0.10 or later
- The `git` command-line tool
- A system **libgit2** shared library, 1.7 through 1.9 (`apt install libgit2-1.9`, `brew install libgit2`, ...).
  Neogit reads repository state in-process through libgit2, so the library is required: without it
  Neogit refuses to open and says how to install it, or how to point `libgit2_path` at it. Write
  operations and interactive flows still run the `git` command line. Opening the status buffer
  starts no git process either — the repository is discovered in-process. One is started when a
  `GIT_DIR` / `GIT_WORK_TREE` / `GIT_CONFIG_*`-style environment variable is set (discovery then
  asks git, the only thing that agrees with that environment), and `graph_style = "ascii"` starts
  one for the commit graph. When a cold open does have to wait longer than a moment, the page fills
  in from the top as each part is ready.

## Usage

You can either open Neogit by using the `Neogit` command:

```vim
:Neogit             " Open the status buffer in a new tab
:Neogit cwd=<cwd>   " Use a different repository path
:Neogit cwd=%:p:h   " Uses the repository of the current file
:Neogit kind=<kind> " Open specified popup directly
:Neogit commit      " Open commit popup

" Map it to a key
nnoremap <leader>gg <cmd>Neogit<cr>
```

```lua
-- Or via lua api
vim.keymap.set("n", "<leader>gg", "<cmd>Neogit<cr>", { desc = "Open Neogit UI" })
```

Or using the lua api:

```lua
local neogit = require('neogit')

-- open using defaults
neogit.open()

-- open a specific popup
neogit.open({ "commit" })

-- open as a split
neogit.open({ kind = "split" })

-- open with different project
neogit.open({ cwd = "~" })

-- You can map this to a key
vim.keymap.set("n", "<leader>gg", neogit.open, { desc = "Open Neogit UI" })

-- Wrap in a function to pass additional arguments
vim.keymap.set(
    "n",
    "<leader>gg",
    function() neogit.open({ kind = "split" }) end,
    { desc = "Open Neogit UI" }
)
```

The `kind` option can be one of the following values:
- `tab`      (default)
- `replace`
- `split`
- `split_above`
- `split_above_all`
- `split_below`
- `split_below_all`
- `vsplit`
- `floating`
- `auto` (`vsplit` if window would have 80 cols, otherwise `split`)

## Configuration

You can configure neogit by running the `require('neogit').setup {}` function, passing a table as the argument.

<details>
<summary>Default Config</summary>

```lua
local neogit = require("neogit")

neogit.setup {
  -- Use Treesitter to apply syntax highlighting to diff hunks
  treesitter_diff_highlight = true,
  -- Apply word-diff highlights to diff hunks
  word_diff_highlight = true,
  -- Hides the hints at the top of the status buffer
  -- Disables changing the buffer highlights based on where the cursor is.
  disable_context_highlighting = false,
  -- Disables signs for sections/items
  disable_signs = false,
  -- Path to git executable. Defaults to "git". Can be used to specify a custom git binary or wrapper script.
  git_executable = "git",
  -- Offer to force push when branches diverge
  prompt_force_push = true,
  -- Request confirmation when amending already published commits
  prompt_amend_commit = true,
  -- Changes what mode the Commit Editor starts in. `true` will leave nvim in normal mode, `false` will change nvim to
  -- insert mode, and `"auto"` will change nvim to insert mode IF the commit message is empty, otherwise leaving it in
  -- normal mode.
  disable_insert_on_commit = "auto",
  -- When enabled, will watch the `.git/` directory for changes and refresh the status buffer in response to filesystem
  -- events.
  filewatcher = {
    interval = 1000,
    enabled = true,
  },
  -- "ascii"   is the graph the git CLI generates (it runs `git log --graph`, the one git process a cold open can still start)
  -- "unicode" is the graph like https://github.com/rbong/vim-flog
  -- "kitty"   is the graph like https://github.com/isakbm/gitgraph.nvim - use https://github.com/rbong/flog-symbols if you don't use Kitty
  graph_style = "unicode",
  -- Show relative date by default. When set, use `strftime` to display dates
  commit_date_format = nil,
  log_date_format = nil,
  -- When set, used to format the diff. Requires *baleia* to colorize text with ANSI escape sequences. An example for `Delta` is `{ 'delta', '--width', '117' }`. For `Delta`, hyperlinks must be disabled when called by `neogit`, for text to be colorized properly.
  log_pager = nil,
  -- Show message with spinning animation when a git command is running.
  process_spinner = false,
  -- Used to generate URL's for branch popup action "pull request", "open commit" and "open tree"
  git_services = {
    ["github.com"] = {
      pull_request = "https://github.com/${owner}/${repository}/compare/${branch_name}?expand=1",
      commit = "https://github.com/${owner}/${repository}/commit/${oid}",
      tree = "https://${host}/${owner}/${repository}/tree/${branch_name}",
    },
    ["bitbucket.org"] = {
      pull_request = "https://bitbucket.org/${owner}/${repository}/pull-requests/new?source=${branch_name}&t=1",
      commit = "https://bitbucket.org/${owner}/${repository}/commits/${oid}",
      tree = "https://bitbucket.org/${owner}/${repository}/branch/${branch_name}",
    },
    ["gitlab.com"] = {
      pull_request = "https://gitlab.com/${owner}/${repository}/merge_requests/new?merge_request[source_branch]=${branch_name}",
      commit = "https://gitlab.com/${owner}/${repository}/-/commit/${oid}",
      tree = "https://gitlab.com/${owner}/${repository}/-/tree/${branch_name}?ref_type=heads",
    },
    ["azure.com"] = {
      pull_request = "https://dev.azure.com/${owner}/_git/${repository}/pullrequestcreate?sourceRef=${branch_name}&targetRef=${target}",
      commit = "",
      tree = "",
    },
    ["codeberg.org"] = {
      pull_request = "https://${host}/${owner}/${repository}/compare/${branch_name}",
      commit = "https://${host}/${owner}/${repository}/commit/${oid}",
      tree = "https://${host}/${owner}/${repository}/src/branch/${branch_name}",
    },
  },
  -- Allows a different telescope sorter. Defaults to 'fuzzy_with_index_bias'. The example below will use the native fzf
  -- sorter instead. By default, this function returns `nil`.
  telescope_sorter = function()
    return require("telescope").extensions.fzf.native_fzf_sorter()
  end,
  -- Persist the values of switches/options within and across sessions
  remember_settings = true,
  -- Scope persisted settings on a per-project basis
  use_per_project_settings = true,
  -- Table of settings to never persist. Uses format "Filetype--cli-value"
  ignored_settings = {},
  -- Configure highlight group features
  highlight = {
    italic = true,
    bold = true,
    underline = true
  },
  -- Set to false if you want to be responsible for creating _ALL_ keymappings
  use_default_keymaps = true,
  -- Neogit refreshes its internal state after specific events, which can be expensive depending on the repository size.
  -- Disabling `auto_refresh` will make it so you have to manually refresh the status after you open it.
  auto_refresh = true,
  -- Value used for `--sort` option for `git branch` command
  -- By default, branches will be sorted by commit date descending
  -- Flag description: https://git-scm.com/docs/git-branch#Documentation/git-branch.txt---sortltkeygt
  -- Sorting keys: https://git-scm.com/docs/git-for-each-ref#_options
  sort_branches = "-committerdate",
  -- Value passed to the `--<commit_order>-order` flag of the `git log` command
  -- Determines how commits are traversed and displayed in the log / graph:
  --   "topo"         topological order (parents always before children, good for graphs, slower on large repos)
  --   "date"         chronological order by commit date
  --   "author-date"  chronological order by author date
  --   ""             disable explicit ordering (fastest, recommended for very large repos)
  commit_order = "topo",
  -- Default for new branch name prompts
  initial_branch_name = "",
  -- Default for rename branch prompt. If not set, the current branch name is used
  initial_branch_rename = nil,
  -- Change the default way of opening neogit
  kind = "tab",
  -- Floating window style 
  floating = {
    relative = "editor",
    width = 0.8,
    height = 0.7,
    style = "minimal",
    border = "rounded",
  },
  -- Disable line numbers
  disable_line_numbers = true,
  -- Disable relative line numbers
  disable_relative_line_numbers = true,
  -- The time after which an output console is shown for slow running commands
  console_timeout = 2000,
  -- Automatically show console if a command takes more than console_timeout milliseconds
  auto_show_console = true,
  -- Automatically close the console if the process exits with a 0 (success) status
  auto_close_console = true,
  notification_icon = "󰊢",
  status = {
    -- Show a subtle "No changes" placeholder in place of the file sections
    -- when the worktree is clean, instead of them silently vanishing.
    show_no_changes = true,
    recent_commit_count = 10,
    mode_padding = 1,
    -- Single-letter mode column: each mode shows its porcelain code letter;
    -- conflict codes stay two-letter. ["?"] marks untracked files.
    mode_text = {
      M = "M",
      N = "N",
      A = "A",
      D = "D",
      C = "C",
      U = "U",
      R = "R",
      T = "T",
      DD = "DD",
      AU = "AU",
      UD = "UD",
      UA = "UA",
      DU = "DU",
      AA = "AA",
      UU = "UU",
      ["?"] = "?",
    },
    -- Show file diffs in a separate preview window that follows the
    -- cursor: moving onto a file item renders its diff in the split
    -- automatically; leaving the file items hides it. C-d/C-u scroll the
    -- preview from the status buffer. This is the standard - and only -
    -- diff view for the status buffer: hunks never render inline. Diffs
    -- load asynchronously (a cancellable git process with a loading
    -- placeholder), so a slow diff never blocks cursor movement.
    diff_preview = {
      enabled = true,
      kind = "vsplit", -- "split" | "vsplit" | "tab" (float is not supported)
      debounce = 200, -- ms to wait after cursor movement before updating
      -- Custom content source: return { filetype = "diff", lines = {...} }
      -- to take over the preview body completely (the buffer filetype is set
      -- to the returned value, so external renderers can hook in via the
      -- FileType event, e.g. diffs.nvim); return nil to use the built-in
      -- renderer. Signature: fun(item, section)
      content = nil,
      -- Preview window width in columns (vsplit only): a number, a
      -- fun(columns) callback, or nil for auto (60% when the editor is over
      -- 120 columns, else 50%)
      width = nil,
    },
  },
  -- Background `git fetch` when the status buffer opens, so the Head line's
  -- ↓N behind counter stays current without a manual fetch. A fetch that
  -- moves the upstream ref triggers one refresh; the fetch NEVER pulls,
  -- merges or rebases anything, and failures stay silent (remotes without
  -- cached credentials fail fast instead of hanging on a credential prompt).
  auto_fetch = {
    enabled = true,
  },
  -- AI Commit ("m" in the commit popup): commits with a generated message
  -- without opening the editor. Two ways to configure:
  --   1. Declarative (recommended): set `model` (+ optionally `url`,
  --      `api_token_env`, `prompt`) and neogit's built-in OpenAI-compatible
  --      client does the rest - works with DeepSeek, Ollama, LM Studio,
  --      vLLM, OpenRouter, ... anything speaking {url}/chat/completions.
  --   2. Full control: set `generator` and produce the message however you
  --      like; it takes precedence over the built-in client.
  -- Any failure (missing config, error, empty message, timeout) falls back
  -- to the regular editor-based commit.
  ai_commit = {
    generator = nil, -- fun(done: fun(message: string), ctx: { files: string[], diff: string })
    --            full-control escape hatch: plug in any LLM stack here
    --            (e.g. llm.nvim - see the optional dependency in Installation)
    backend = "openai",
    url = nil, -- default api.openai.com/v1 (ollama: localhost:11434/v1)
    model = nil, -- e.g. "deepseek-flash"; required for the built-in client
    api_token_env = "OPENAI_API_KEY", -- env var holding the bearer token
    prompt = nil, -- string or fun(ctx): string; default asks for a
    --           conventional-commit single-line subject
    timeout = 30, -- seconds before falling back to the editor
    -- Thinking/reasoning models are slow for one-line commit messages.
    -- Injects the known vendor's off-switch into the request body:
    --   ollama -> think=false | api.deepseek.com -> thinking.type="disabled"
    --   dashscope -> enable_thinking=false | openrouter -> reasoning.enabled=false
    --   api.openai.com -> reasoning_effort="minimal"
    -- Unknown endpoints are left untouched (use extra_body there).
    disable_thinking = false,
    -- Extra fields deep-merged into the request body (wins over the
    -- disable_thinking presets). Recipes:
    --   vLLM / LM Studio: { chat_template_kwargs = { enable_thinking = false } }
    --   DashScope Qwen:   { enable_thinking = false }
    --   DeepSeek:         { thinking = { type = "disabled" } }
    -- (Qwen3 also honors a "/no_think" suffix in `prompt` on any backend.)
    extra_body = nil,
    -- Extra HTTP headers, for gateways controlled via headers:
    --   { ["X-Some-Gateway-Switch"] = "value" }
    extra_headers = nil,
    -- Troubleshooting: generation errors and failed-commit stderr (e.g. a
    -- commit-msg hook rejecting the message) appear in the notification
    -- itself; the full details go to the log, which is off by default -
    -- export NEOGIT_LOG_FILE=1 (and NEOGIT_LOG_LEVEL=debug) to capture them.
  },
  commit_editor = {
    kind = "tab",
    show_staged_diff = false,
    -- Accepted values:
    -- "split" to show the staged diff below the commit editor
    -- "vsplit" to show it to the right
    -- "split_above" Like :top split
    -- "vsplit_left" like :vsplit, but open to the left
    -- "auto" "vsplit" if window would have 80 cols, otherwise "split"
    staged_diff_split_kind = "split",
    spell_check = true,
  },
  commit_select_view = {
    kind = "tab",
  },
  commit_view = {
    kind = "vsplit",
    verify_commit = vim.fn.executable("gpg") == 1, -- Can be set to true or false, otherwise we try to find the binary
  },
  log_view = {
    kind = "tab",
  },
  rebase_editor = {
    kind = "auto",
  },
  reflog_view = {
    kind = "tab",
  },
  merge_editor = {
    kind = "auto",
  },
  preview_buffer = {
    kind = "floating_console",
  },
  popup = {
    kind = "popup",
    show_title = false,
  },
  stash = {
    kind = "tab",
  },
  refs_view = {
    kind = "tab",
  },
  signs = {
    -- { CLOSED, OPENED }
    item = { ">", "v" },
    section = { ">", "v" },
  },
  -- Nerd font icons. sections: shown before status section titles (set an
  -- entry to nil to disable that section's icon). file_icons: shown before
  -- file names in the status buffer; keys are lowercase file extensions
  -- ("default" for unknown types, "submodule" for submodules, "directory"
  -- for file-tree rows); set the whole table to nil to disable file icons.
  -- When nvim-web-devicons is installed it takes precedence (colored,
  -- per-type icons) unless use_devicons is false.
  use_devicons = true,
  icons = {
    sections = {
      untracked = "󰝒", -- nf-md-file_plus
      unstaged = "󰷈", -- nf-md-file_document_edit
      staged = "󰸞", -- nf-md-check_bold
      stashes = "󰏗", -- nf-md-package_variant_closed
      recent = "󰜘", -- nf-md-source_commit
      merge = "󰘭", -- nf-md-source_merge
      rebase = "󰘬", -- nf-md-source_branch
      cherry_pick = "󰆏", -- nf-md-content_copy
      revert = "󰕌", -- nf-md-undo
      bisect = "󰍉", -- nf-md-magnify
    },
    file_icons = {
      default = "󰈔", -- nf-md-file
      submodule = "󰳏", -- nf-md-source_repository
      directory = "󰉋", -- nf-md-folder (file-tree directory rows)
      lua = "󰢱", -- nf-md-language_lua
      py = "󰌠", -- nf-md-language_python
      js = "󰌞", -- nf-md-language_javascript
      ts = "󰛦", -- nf-md-language_typescript
      json = "󰘦", -- nf-md-code_json
      md = "󰍔", -- nf-md-language_markdown
      html = "󰌝", -- nf-md-language_html5
      css = "󰌜", -- nf-md-language_css3
      go = "󰟓", -- nf-md-language_go
      rs = "󱘗", -- nf-md-language_rust
      c = "󰙱", -- nf-md-language_c
      h = "󰙲", -- nf-md-language_cpp
      cpp = "󰙲", -- nf-md-language_cpp
      sh = "󱆃", -- nf-md-bash
      txt = "󰈙", -- nf-md-file_document
      png = "󰈟", -- nf-md-file_image
      -- ... (jpg/jpeg/gif/svg map to the image icon too; see
      -- lua/neogit/config.lua for the full default table)
    },
  },
  -- Each Integration is auto-detected through plugin presence, however, it can be disabled by setting to `false`
  integrations = {
    -- If enabled, use telescope for menu selection rather than vim.ui.select.
    -- Allows multi-select and some things that vim.ui.select doesn't.
    telescope = nil,
    -- Neogit only provides inline diffs. If you want a more traditional way to look at diffs, you can use `diffview`.
    -- The diffview integration enables the diff popup.
    --
    -- Requires you to have `sindrets/diffview.nvim` installed.
    diffview = nil,

    -- Alternative diff viewer integration.
    -- Requires you to have `esmuellert/codediff.nvim` installed.
    codediff = nil,

    -- If enabled, uses fzf-lua for menu selection. If the telescope integration
    -- is also selected then telescope is used instead
    -- Requires you to have `ibhagwan/fzf-lua` installed.
    fzf_lua = nil,

    -- If enabled, uses mini.pick for menu selection. If the telescope integration
    -- is also selected then telescope is used instead
    -- Requires you to have `echasnovski/mini.pick` installed.
    mini_pick = nil,

    -- If enabled, uses snacks.picker for menu selection. If the telescope integration
    -- is also selected then telescope is used instead
    -- Requires you to have `folke/snacks.nvim` installed.
    snacks = nil,
  },
  -- Which diff viewer to use. nil = auto-detect (tries diffview first, then codediff).
  -- Can be "diffview" or "codediff".
  diff_viewer = nil,
  sections = {
    -- Reverting/Cherry Picking
    sequencer = {
      folded = false,
      hidden = false,
    },
    untracked = {
      folded = false,
      hidden = false,
    },
    unstaged = {
      folded = false,
      hidden = false,
    },
    staged = {
      folded = false,
      hidden = false,
    },
    stashes = {
      folded = true,
      hidden = false,
    },
    -- (no unmerged_upstream/unpulled_upstream/unpulled_pushRemote/
    -- unmerged_pushRemote sections: the "Unmerged into"/"Unpulled from"/
    -- "Unpushed to" lists are gone; the Head line's ↑N ↓M counters and its
    -- <cr> range diff replaced them)
    recent = {
      folded = true,
      hidden = false,
    },
    rebase = {
      folded = true,
      hidden = false,
    },
  },
  mappings = {
    commit_editor = {
      ["q"] = "Close",
      ["<c-c><c-c>"] = "Submit",
      ["<c-c><c-k>"] = "Abort",
      ["<m-p>"] = "PrevMessage",
      ["<m-n>"] = "NextMessage",
      ["<m-r>"] = "ResetMessage",
    },
    commit_editor_I = {
      ["<c-c><c-c>"] = "Submit",
      ["<c-c><c-k>"] = "Abort",
    },
    rebase_editor = {
      ["p"] = "Pick",
      ["r"] = "Reword",
      ["e"] = "Edit",
      ["s"] = "Squash",
      ["f"] = "Fixup",
      ["x"] = "Execute",
      ["d"] = "Drop",
      ["b"] = "Break",
      ["q"] = "Close",
      ["<cr>"] = "OpenCommit",
      ["gk"] = "MoveUp",
      ["gj"] = "MoveDown",
      ["<c-c><c-c>"] = "Submit",
      ["<c-c><c-k>"] = "Abort",
      ["[c"] = "OpenOrScrollUp",
      ["]c"] = "OpenOrScrollDown",
    },
    rebase_editor_I = {
      ["<c-c><c-c>"] = "Submit",
      ["<c-c><c-k>"] = "Abort",
    },
    finder = {
      ["<cr>"] = "Select",
      ["<c-c>"] = "Close",
      ["<esc>"] = "Close",
      ["<c-n>"] = "Next",
      ["<c-p>"] = "Previous",
      ["<down>"] = "Next",
      ["<up>"] = "Previous",
      ["<tab>"] = "InsertCompletion",
      ["<c-y>"] = "CopySelection",
      ["<space>"] = "MultiselectToggleNext",
      ["<s-space>"] = "MultiselectTogglePrevious",
      ["<c-j>"] = "NOP",
      ["<ScrollWheelDown>"] = "ScrollWheelDown",
      ["<ScrollWheelUp>"] = "ScrollWheelUp",
      ["<ScrollWheelLeft>"] = "NOP",
      ["<ScrollWheelRight>"] = "NOP",
      ["<LeftMouse>"] = "MouseClick",
      ["<2-LeftMouse>"] = "NOP",
    },
    -- Setting any of these to `false` will disable the mapping.
    popup = {
      ["?"] = "HelpPopup",
      ["A"] = "CherryPickPopup",
      ["d"] = "DiffPopup",
      ["M"] = "RemotePopup",
      ["P"] = "PushPopup",
      ["X"] = "ResetPopup",
      ["Z"] = "StashPopup",
      ["i"] = "IgnorePopup",
      ["t"] = "TagPopup",
      ["b"] = "BranchPopup",
      ["B"] = "BisectPopup",
      ["w"] = "WorktreePopup",
      ["c"] = "CommitPopup",
      ["f"] = "FetchPopup",
      ["l"] = "LogPopup",
      ["m"] = "MergePopup",
      ["p"] = "PullPopup",
      ["r"] = "RebasePopup",
      ["v"] = "RevertPopup",
    },
    status = {
      ["j"] = "MoveDown",
      ["k"] = "MoveUp",
      ["o"] = "GoToFile",
      ["O"] = "OpenTree",
      ["q"] = "Close",
      ["I"] = "InitRepo",
      ["1"] = "Depth1",
      ["2"] = "Depth2",
      ["3"] = "Depth3",
      ["4"] = "Depth4",
      ["Q"] = "Command",
      ["<tab>"] = "Toggle",
      ["za"] = "Toggle",
      ["zo"] = "OpenFold",
      ["x"] = "Discard",
      ["s"] = "Stage",
      ["S"] = "StageUnstaged",
      ["<c-s>"] = "StageAll",
      ["u"] = "Unstage",
      ["K"] = "Untrack",
      ["U"] = "UnstageStaged",
      ["y"] = "ShowRefs",
      ["$"] = "CommandHistory",
      ["Y"] = "YankSelected",
      ["gp"] = "GoToParentRepo",
      ["<c-r>"] = "RefreshBuffer",
      ["<cr>"] = "GoToFile",
      ["<s-cr>"] = "PeekFile",
      ["<c-v>"] = "VSplitOpen",
      ["<c-x>"] = "SplitOpen",
      ["<c-t>"] = "TabOpen",
      ["{"] = "GoToPreviousHunkHeader",
      ["}"] = "GoToNextHunkHeader",
      ["[c"] = "OpenOrScrollUp",
      ["]c"] = "OpenOrScrollDown",
      ["<c-k>"] = "PeekUp",
      ["<c-j>"] = "PeekDown",
      ["<c-n>"] = "NextSection",
      ["<c-p>"] = "PreviousSection",
    },
  },
}
```
</details>

### Status buffer Head Line

The top of the status buffer shows the Head Line: `<sync> <repo> → <branch>` -
the divergence counters (`↑N` ahead, `↓M` behind, `✓` in sync) lead the line,
followed by the repository name and the current branch (the abbreviated oid
when HEAD is detached).

Pressing `<cr>` on the Head Line opens **Repository Details** in a
right-side split: the Head, upstream (Merge), pushRemote (Push), Tag and
Divergence info, with the unpushed and incoming changes embedded as rendered
diffs. The buffer is a snapshot - it never refreshes; close it with `q` or
`<esc>`.

### File diff preview

With `status.diff_preview.enabled = true`, diffs render in a separate window
instead of hunks expanding inline in the status buffer. The preview follows the
cursor: moving onto a file item renders its diff (after `debounce` ms), moving
off the file items hides it, and `C-d`/`C-u` scroll the preview straight from
the status buffer. Diffs load asynchronously (a cancellable git process with a
loading placeholder), so a slow diff never blocks the cursor.

The built-in renderer needs no extra plugins. For full control over the body,
set `content` to return `{ filetype, lines }` - the preview buffer gets that
filetype, so external renderers can hook in via the `FileType` event. The
example below pipes the raw `git diff` and collapses the four-line file header
into a single `path (mode)` line:

```lua
neogit.setup({
  status = {
    diff_preview = {
      enabled = true,
      kind = "vsplit", -- "split" | "vsplit" | "tab"
      debounce = 200,
      content = function(item, section)
        -- item.name: path relative to the repository root
        -- item.mode / item.original_name are also available
        -- section: "untracked" | "unstaged" | "staged"
        --
        -- A file that was staged and then modified again appears in BOTH the
        -- "staged" and "unstaged" sections; the two must diff against
        -- different baselines, or both would show the full HEAD diff:
        --   staged   -> index vs HEAD (--cached: staged hunks only)
        --   unstaged -> worktree vs index (hunks changed since staging)
        local cmd
        if section == "untracked" then
          cmd = { "git", "diff", "--no-color", "--no-index", "/dev/null", item.name }
        elseif section == "staged" then
          cmd = { "git", "diff", "--no-color", "--cached", "--", item.name }
        else -- unstaged
          cmd = { "git", "diff", "--no-color", "--", item.name }
        end

        local out = vim.system(cmd, { text = true }):wait().stdout or ""
        if out == "" then
          return nil -- empty diff: the item no longer matches the worktree
        end

        -- Collapse `diff --git`/`index`/`---`/`+++` into "path (mode)";
        -- keep everything from the first @@ hunk header on.
        local lines = vim.split(out, "\n", { plain = true })
        local path = lines[1]:match("^diff %-%-git a/(.*) b/") or item.name
        local collapsed = { ("%s (%s)"):format(path, item.mode or "?") }
        for i = 2, #lines do
          if vim.startswith(lines[i], "@@") then
            for j = i, #lines do
              collapsed[#collapsed + 1] = lines[j]
            end
            break
          end
        end

        return { filetype = "diff", lines = collapsed }
      end,
    },
  },
})
```

Returning `nil` (or the callback erroring) falls back to the built-in
renderer.

**External dependencies:** none are required - the built-in renderer and the
example above need only `git` in your `PATH`. Optional:

- [barrettruth/diffs.nvim](https://github.com/barrettruth/diffs.nvim)
  renders raw `diff`-filetype buffers (word-level highlights, treesitter
  intra-diff, ...). It attaches via the `FileType` event, so it takes over the
  preview above. It hooks `git`/`gitcommit` buffers by default; add `diff` to
  cover this preview too:

  ```lua
  vim.g.diffs = { extra_filetypes = { "diff" } }
  ```

  It is listed under Installation as an optional dependency.


## Popups

The following popup menus are available from all buffers:
- Bisect
- Branch + Branch Config
- Cherry Pick
- Commit
- Diff
- Fetch
- Ignore
- Log
- Merge
- Pull
- Push
- Rebase
- Remote + Remote Config
- Reset
- Revert
- Stash
- Tag
- Worktree

Many popups will use whatever is currently under the cursor or selected as input for an action. For example, to cherry-pick a range of commits from the log view, a linewise visual selection can be made, and using either `apply` or `pick` from the cherry-pick menu will use the selection.

This works for just about everything that has an object-ID in git, and if you find one that you think _should_ work but doesn't, open an issue :)

## Highlight Groups

See the built-in documentation for a comprehensive list of highlight groups. If your theme doesn't style a particular group, we'll try our best to do a nice job.

## Hooks

Neogit supports hooks for the following actions:

| Hook                | Description                    | Hook Data                 |
| ------------------- | ------------------------------ | ------------------------- |
| `PreBranchCheckout` | Before a branch is checked out | `{ branch_name: string }` |

## Events

Neogit emits the following events:

| Event                   | Description                              | Event Data                                      |
|-------------------------|------------------------------------------|-------------------------------------------------|
| `NeogitStatusRefreshed` | Status has been reloaded                 | `{}`                                            |
| `NeogitCommitComplete`  | Commit has been created                  | `{}`                                            |
| `NeogitPushComplete`    | Push has completed                       | `{}`                                            |
| `NeogitPullComplete`    | Pull has completed                       | `{}`                                            |
| `NeogitFetchComplete`   | Fetch has completed                      | `{}`                                            |
| `NeogitBranchCreate`    | Branch was created, starting from `base` | `{ branch_name: string, base: string? }`        |
| `NeogitBranchDelete`    | Branch was deleted                       | `{ branch_name: string }`                       |
| `NeogitBranchCheckout`  | Branch was checked out                   | `{ branch_name: string }`                       |
| `NeogitBranchReset`     | Branch was reset to a commit/branch      | `{ branch_name: string, resetting_to: string }` |
| `NeogitBranchRename`    | Branch was renamed                       | `{ branch_name: string, new_name: string }`     |
| `NeogitRebase`        | A rebase finished                        | `{ commit: string, status: "ok"\|"conflict" }`    |
| `NeogitReset`         | A branch was reset to a certain commit   | `{ commit: string, mode: "soft"\|"mixed"\|"hard"\|"keep"\|"index" }` |
| `NeogitTagCreate`     | A tag was placed on a certain commit     | `{ name: string, ref: string }`                   |
| `NeogitTagDelete`     | A tag was removed                        | `{ name: string }`                                |
| `NeogitCherryPick`    | One or more commits were cherry-picked    | `{ commits: string[] }`                          |
| `NeogitMerge`         | A merge finished                          | `{ branch: string, args = string[], status: "ok"\|"conflict" }` |
| `NeogitStash`         | A stash finished                          | `{ success: boolean }` |

## Versioning

Neogit follows semantic versioning.

## Compatibility

The `master` branch will always be compatible with the latest **stable** release of Neovim, and usually with the latest **nightly** build as well.

## Contributing

See [CONTRIBUTING.md](https://github.com/NeogitOrg/neogit/blob/master/CONTRIBUTING.md) for more details.

## Contributors

<a href="https://github.com/NeogitOrg/Neogit/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=NeogitOrg/Neogit" />
</a>

## Special Thanks

- [kolja](https://github.com/kolja) for the Neogit Logo
- [gitgraph.nvim](https://github.com/isakbm/gitgraph.nvim) for the "kitty" git graph renderer
- [vim-flog](https://github.com/rbong/vim-flog) for the "unicode" git graph renderer

