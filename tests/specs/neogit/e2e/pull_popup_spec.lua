-- Lua port of spec/popups/pull_popup_spec.rb (E2E).
--
-- Parity notes:
--   * rspec's `:popup` shared context (spec/support/shared.rb) is ported
--     as popup_context() below: it opens the popup via the keymap in a
--     before_each and registers the 4 standard examples.
--   * Expected strings are byte-exact 80-column rows captured from the
--     live popup on this fork (the literals carry their trailing spaces;
--     row() only pads as a safety net).
--   * Reference baseline (rspec, cli backend, this fork): 15 examples;
--     its one failure ("renders view properly") was the upstream snapshot,
--     the view below is pinned to this fork's popup.
local child_nvim = require("tests.util.child_nvim")
local e2e = require("tests.util.e2e")

local nvim
local workdir

local function boot(opts)
  opts = opts or {}
  if nvim then
    nvim:teardown()
  end
  workdir = e2e.repo { remote_origin = opts.remote_origin }
  nvim = child_nvim.new()
  nvim:setup(workdir, opts.config)
end

local function row(s)
  return s .. (" "):rep(80 - #s)
end

-- Port of the rspec `:popup` shared context: `before { nvim.keys(keymap) }`
-- plus its 4 examples.
local function popup_context(keymap, view)
  before_each(function()
    nvim:keys(keymap)
  end)

  it("raises no errors", function()
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)

  it("raises no errors with detached HEAD", function()
    nvim:keys("<esc>") -- close popup

    -- Detach HEAD
    e2e.git(workdir, "commit", "--allow-empty", "-qm", "dummy commit")
    e2e.git(workdir, "checkout", "HEAD^")

    vim.wait(1000) -- Allow state to propagate (ruby: sleep 1)
    nvim:keys(keymap) -- open popup
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)

  it("has correct filetype", function()
    assert.equals("NeogitPopup", nvim:filetype())
  end)

  it("renders view properly", function()
    -- screen#index parity: first occurrence of each exact row.
    local screen = nvim:screen()
    local first
    local all_found = true
    for i, line in ipairs(view) do
      local at
      for r, content in ipairs(screen) do
        if content == line then
          at = r
          break
        end
      end
      if not at then
        all_found = false
        break
      end
      if i == 1 then
        first = at
      end
    end
    assert.truthy(all_found, "not every view row is on screen")
    for i, line in ipairs(view) do
      assert.equals(line, screen[first + i - 1], ("view row %d"):format(i))
    end
  end)
end

-- Ports of include_examples "interaction" / "argument" (identical bodies).
local function interaction(key)
  it(("raises no errors with '%s'"):format(key), function()
    nvim:keys(key)
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)
end

local argument = interaction

describe("Pull Popup", function()
  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  local view = {
    row(" Variables                                                                      "),
    row(" r branch.master.rebase [true|false|pull.rebase:false]                          "),
    row("                                                                                "),
    row(" Arguments                                                                      "),
    row(" -f Fast-forward only (--ff-only)                                               "),
    row(" -r Rebase local commits (--rebase)                                             "),
    row(" -a Autostash (--autostash)                                                     "),
    row(" -t Fetch tags (--tags)                                                         "),
    row(" -F Force (--force)                                                             "),
    row("                                                                                "),
    row("  Pull into master from           Configure                                     "),
    row("  p pushRemote, setting that      C Set variables...                            "),
    row("  u @{upstream}, creating it                                                    "),
    row("  e elsewhere                                                                   "),
  }

  -- :git + :nvim + :popup shared contexts for the standard examples.
  describe("popup", function()
    before_each(function()
      boot()
    end)

    popup_context("p", view)

    interaction("r")
    interaction("-f")
    interaction("-r")
    interaction("-a")
    interaction("-t")
    interaction("-F")
    interaction("p")
    interaction("u")
    interaction("e")
    interaction("C")
  end)

  describe("Actions", function()
    describe("Pull from elsewhere", function()
      before_each(function()
        boot { remote_origin = true }
        nvim:keys("p") -- :popup shared context before hook

        e2e.git(workdir, "push", "origin", "master")
        e2e.write_file(workdir, "remote_file.txt", "from remote")
        e2e.git(workdir, "add", "remote_file.txt")
        e2e.git(workdir, "commit", "-qm", "remote commit")
        e2e.git(workdir, "push", "origin", "master")
        e2e.git(workdir, "reset", "--hard", "HEAD^")
        nvim:refresh()
      end)

      it("pulls commits from a remote branch", function()
        nvim:keys("e")
        nvim:keys("origin/master<cr>")
        e2e.await(function()
          local log = e2e.git(workdir, "log", "-3", "--format=%s")
          assert.truthy(log:find("remote commit", 1, true), log)
        end)
      end)
    end)
  end)
end)
