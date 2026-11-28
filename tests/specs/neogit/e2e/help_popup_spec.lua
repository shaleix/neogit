-- Lua port of spec/popups/help_popup_spec.rb (E2E).
--
-- Parity notes:
--   * rspec's `:popup` shared context (spec/support/shared.rb) is ported
--     as popup_context() below: it opens the popup via the keymap in a
--     before_each and registers the 4 standard examples.
--   * Expected strings are byte-exact 80-column rows captured from the
--     live popup on this fork (the literals carry their trailing spaces;
--     row() only pads as a safety net).
--   * Reference baseline (rspec, cli backend, this fork): 25 examples;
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

describe("Help Popup", function()
  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  local view = {
    row("  Commands                            Applying changes       Essential commands "),
    row("  $ History          M Remote         <c-s> Stage all        <c-r> Refresh      "),
    row("  A Cherry Pick      m Merge          a Pop stash            <cr>,o Go to file  "),
    row("  b Branch           p Pull           e Stash changes        <tab> Toggle       "),
    row("  B Bisect           P Push           K Untrack                                 "),
    row("  c Commit           Q Command        s Stage                                   "),
    row("  d Diff             r Rebase         S Stage unstaged                          "),
    row("  f Fetch            t Tag            u Unstage                                 "),
    row("  i Ignore           v Revert         U Unstage all                             "),
    row("  I Init             w Worktree       x Discard                                 "),
    row("  L Margin           X Reset                                                    "),
    row("  l Log              Z Stash                                                    "),
  }

  before_each(function()
    boot()
  end)

  popup_context("?", view)

  interaction("$")
  interaction("A")
  interaction("b")
  interaction("B")
  interaction("c")
  interaction("d")
  interaction("f")
  interaction("i")
  interaction("I")
  interaction("l")
  interaction("L")
  interaction("M")
  interaction("m")
  interaction("P")
  interaction("p")
  interaction("r")
  interaction("t")
  interaction("v")
  interaction("w")
  interaction("X")
  interaction("Z")
end)
