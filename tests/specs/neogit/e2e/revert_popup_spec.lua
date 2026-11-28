-- Lua port of spec/popups/revert_popup_spec.rb (E2E).
--
-- Parity notes:
--   * rspec's `:popup` shared context (spec/support/shared.rb) is ported
--     as popup_context() below: it opens the popup via the keymap in a
--     before_each and registers the 4 standard examples.
--   * Expected strings are byte-exact 80-column rows captured from the
--     live popup on this fork (the literals carry their trailing spaces;
--     row() only pads as a safety net).
--   * Reference baseline (rspec, cli backend, this fork): 13 examples;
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

describe("Revert Popup", function()
  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  local view = {
    row(" Arguments                                                                      "),
    row(" =m Replay merge relative to parent (--mainline=)                               "),
    row(" -e Edit commit messages (--edit)                                               "),
    row(" -E Don't edit commit messages (--no-edit)                                      "),
    row(" -s Add Signed-off-by lines (--signoff)                                         "),
    row(" =s Strategy (--strategy=)                                                      "),
    row(" -S Sign using gpg (--gpg-sign=)                                                "),
    row("                                                                                "),
    row("  Revert                                                                        "),
    row("  v Commit(s)                                                                   "),
    row("  V Changes                                                                     "),
  }

  before_each(function()
    boot()
  end)

  popup_context("v", view)

  interaction("v")
  interaction("V")
  argument("=m")
  argument("-e")
  argument("-E")
  argument("-s")
  argument("=s")
  argument("-S")

  describe("Actions", function()
    describe("Revert Changes", function()
      before_each(function()
        e2e.write_file(workdir, "new_file.txt", "content to revert")
        e2e.git(workdir, "add", "new_file.txt")
        e2e.git(workdir, "commit", "-qm", "add new_file")
        nvim:refresh()
      end)

      it("reverts a commit's changes without opening an editor", function()
        nvim:keys("-E") -- --no-edit: skip commit message editor
        nvim:keys("V") -- Revert Changes action
        nvim:keys("master<cr>") -- master points to HEAD (add new_file commit)
        e2e.await(function()
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_file.txt") ~= nil)
        end)
      end)
    end)
  end)
end)
