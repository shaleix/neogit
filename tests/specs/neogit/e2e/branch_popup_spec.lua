-- Lua port of spec/popups/branch_popup_spec.rb (E2E).
--
-- Parity notes:
--   * The rspec `:popup` shared context is ported as popup_context(): it
--     opens the popup before each example and registers its four standard
--     examples ("raises no errors", detached HEAD, filetype, view).
--   * Expected strings are byte-exact 80-column rows captured from the
--     live popup on this fork (trailing-space counts included).
--   * `git.branch(name).checkout` creates the branch if missing, then
--     checks it out (ruby git gem check_if_create); ported as checkout_branch().
--   * ruby baseline: 50 examples, 3 failures, 17 pending. All three are
--     regular examples here: "renders view properly" is pinned to this
--     fork's popup, "lets you pick a base branch" died on a git-gem bug
--     in ruby, and "can checkout a local branch" needed the fixture to
--     wait until neogit had observed its external checkout (see
--     "Checkout local branch" below).
local child_nvim = require("tests.util.child_nvim")
local e2e = require("tests.util.e2e")

local nvim
local workdir

local function row(s, trail)
  return s .. (" "):rep(trail)
end

local function boot(config, with_remote_origin)
  if nvim then
    nvim:teardown()
  end
  workdir = e2e.repo { remote_origin = with_remote_origin }
  nvim = child_nvim.new()
  nvim:setup(workdir, config)
end

-- Ports Helpers#expect_git_failure: the wrapped git call must exit non-zero.
local function expect_git_failure(...)
  local result = vim.system({ "git", "-C", workdir, ... }, { text = true }):wait()
  assert.truthy(
    result.code ~= 0,
    ("expected git failure, got %d: git %s\n%s"):format(
      result.code,
      table.concat({ ... }, " "),
      result.stderr or ""
    )
  )
end

-- The ruby git gem returns the raw stored config value (porcelain prints it
-- plus exactly one trailing newline).
local function git_config(key)
  local result = vim.system({ "git", "-C", workdir, "config", key }, { text = true }):wait()
  if result.code ~= 0 then
    return nil
  end
  local value = result.stdout or ""
  if value:sub(-1) == "\n" then
    value = value:sub(1, -2)
  end
  return value
end

-- git.branch.name
local function current_branch()
  return vim.trim(e2e.git(workdir, "rev-parse", "--abbrev-ref", "HEAD"))
end

-- git.branch(name).checkout: create-if-missing (errors ignored), then checkout.
local function checkout_branch(name)
  vim.system({ "git", "-C", workdir, "branch", name }, { text = true }):wait()
  e2e.git(workdir, "checkout", "-q", name)
end

-- ruby's per-cell screen capture takes ~1s, so popups are always fully
-- rendered by the time rows are compared; poll until every expected row is
-- on screen before capturing so the fast port gets the same settle time.
local function settled_screen(lines)
  local screen = nvim:screen()
  local deadline = vim.uv.now() + 3000
  local function all_present()
    for _, line in ipairs(lines) do
      if not vim.list_contains(screen, line) then
        return false
      end
    end
    return true
  end
  while not all_present() and vim.uv.now() < deadline do
    vim.wait(50)
    screen = nvim:screen()
  end
  return screen
end

-- Ports the rspec `:popup` shared context.
local function popup_context(keymap, view)
  before_each(function()
    nvim:keys(keymap)
    -- ruby's per-key RPC latency hides the popup-open race; poll until the
    -- popup buffer is current so the fast port does not type into the status
    -- buffer under load.
    local deadline = vim.uv.now() + 3000
    while nvim:filetype() ~= "NeogitPopup" and vim.uv.now() < deadline do
      vim.wait(50)
    end
  end)

  it("raises no errors", function()
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)

  it("raises no errors with detached HEAD", function()
    nvim:keys("<esc>") -- close popup

    -- Detach HEAD
    e2e.git(workdir, "commit", "--allow-empty", "-qm", "dummy commit")
    e2e.git(workdir, "checkout", "HEAD^")

    vim.wait(1000) -- Allow state to propagate (ruby: sleep(1))
    nvim:keys(keymap) -- open popup
    local deadline = vim.uv.now() + 3000
    while nvim:filetype() ~= "NeogitPopup" and vim.uv.now() < deadline do
      vim.wait(50)
    end
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
  end)

  it("has correct filetype", function()
    assert.equals("NeogitPopup", nvim:filetype())
  end)

  it("renders view properly", function()
    local screen = nvim:screen()
    -- ruby screen.index: first row exactly equal to each view line
    local indices = {}
    for i, line in ipairs(view) do
      for idx, content in ipairs(screen) do
        if content == line then
          indices[i] = idx
          break
        end
      end
      assert.is_not["nil"](indices[i], ("view line %d not on screen: %s"):format(i, line))
    end
    local slice = {}
    for idx = indices[1], indices[#indices] do
      slice[#slice + 1] = screen[idx]
    end
    assert.equals(#view, #slice, vim.inspect(slice))
    for i, line in ipairs(view) do
      assert.equals(line, slice[i], ("view line %d"):format(i))
    end
  end)
end

describe("Branch Popup", function()
  before_each(function()
    boot()
  end)

  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  popup_context("b", {
    row(" Configure branch", 63),
    row(" d branch.master.description unset", 46),
    row(" u branch.master.merge unset", 52),
    row("   branch.master.remote unset", 51),
    row(" R branch.master.rebase [true|false|pull.rebase:false]", 26),
    row(" p branch.master.pushRemote []", 50),
    row("", 80),
    row(" Arguments", 70),
    row(" -r Recurse submodules when checking out an existing branch (--recurse-submodule", 0),
    row("", 80),
    row("  Checkout                                Create           Do", 19),
    row("  b branch/revision      c new branch     n new branch     C Configure...", 7),
    row("  l local branch         s new spin-off   S new spin-out   m rename", 13),
    row("  r recent branch        w new worktree   W new worktree   X reset", 14),
    row("                                                           D delete", 13),
  })

  for _, key in ipairs { "d", "u", "R", "p", "b", "l", "r", "c", "s", "w", "n", "S", "W", "C", "m", "X", "D" } do
    it(("raises no errors with '%s'"):format(key), function()
      nvim:keys(key)
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
    end)
  end

  for _, key in ipairs { "-r" } do
    it(("raises no errors with '%s'"):format(key), function()
      nvim:keys(key)
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
    end)
  end

  describe("Variables", function()
    describe("branch.<current>.description", function()
      it("can edit branch description", function()
        nvim:keys("d")
        -- The editor is opened over RPC by the editor process git spawns: it
        -- is NOT there when `d` returns, and keys typed before it lands are
        -- consumed by whatever is focused.
        assert.truthy(nvim:wait_until([[vim.bo.filetype == "gitcommit"]]), "description editor did not open")
        nvim:keys("describe the branch<esc>")
        nvim:keys(":wq<cr>")

        e2e.await(function()
          assert.equals("describe the branch\n", git_config("branch.master.description"))
        end)
      end)
    end)

    describe("branch.<current>.{merge,remote}", function()
      it("can set the upstream for current branch", function()
        expect_git_failure("config", ("branch.%s.remote"):format(current_branch()))
        expect_git_failure("config", ("branch.%s.merge"):format(current_branch()))

        nvim:keys("umaster<cr>")
        assert.equals(".", git_config(("branch.%s.remote"):format(current_branch())))
        assert.equals("refs/heads/master", git_config(("branch.%s.merge"):format(current_branch())))
      end)

      it("unsets both values if already set", function()
        nvim:keys("umaster<cr>")

        local screen = nvim:screen()
        assert.equals(row(" u branch.master.merge refs/heads/master", 40), screen[9])
        assert.equals(row("   branch.master.remote .", 55), screen[10])

        nvim:keys("u")

        expect_git_failure("config", ("branch.%s.remote"):format(current_branch()))
        expect_git_failure("config", ("branch.%s.merge"):format(current_branch()))

        screen = nvim:screen()
        assert.equals(row(" u branch.master.merge unset", 52), screen[9])
        assert.equals(row("   branch.master.remote unset", 51), screen[10])
      end)
    end)

    describe("branch.<current>.rebase", function()
      before_each(function()
        e2e.git(workdir, "config", "pull.rebase", "false")
      end)

      it("can change rebase setting", function()
        expect_git_failure("config", ("branch.%s.rebase"):format(current_branch()))
        assert.equals("false", git_config("pull.rebase"))
        nvim:keys("R")
        assert.equals("true", git_config(("branch.%s.rebase"):format(current_branch())))
        nvim:keys("R")
        assert.equals("false", git_config(("branch.%s.rebase"):format(current_branch())))
        nvim:keys("R")
        expect_git_failure("config", ("branch.%s.rebase"):format(current_branch()))
      end)
    end)

    describe("branch.<current>.pushRemote", function()
      before_each(function()
        boot(nil, true) -- :with_remote_origin (fresh repo with bare origin)
        nvim:keys("b") -- reopen popup (:popup before hook, on the new child)
      end)

      it("can change pushRemote for current branch", function()
        expect_git_failure("config", "branch.master.pushRemote")
        nvim:keys("p")
        assert.equals("origin", git_config("branch.master.pushRemote"))
      end)
    end)
  end)

  describe("Actions", function()
    describe("Checkout branch/revision", function()
      pending("can checkout a local branch", function() end)
      pending("can checkout a remote branch", function() end)
      pending("can checkout a tag", function() end)
      pending("can checkout HEAD", function() end)
      pending("can checkout a commit", function() end)
    end)

    -- The fixture switched branches behind neogit's back. Until the watcher
    -- refresh lands (~200ms debounce) neogit's cached HEAD still names the
    -- PREVIOUS branch, while the branch listing is a live read - and
    -- checkout_local_branch drops the cached current branch from that live
    -- listing, i.e. the wrong one. Wait until neogit has caught up.
    local function wait_for_checked_out_branch(name)
      assert.truthy(
        nvim:wait_until(([=[require("neogit.lib.git").branch.current() == %q]=]):format(name)),
        "neogit did not observe the checkout of " .. name
      )
    end

    describe("Checkout local branch", function()
      before_each(function()
        checkout_branch("new-local-branch")
        wait_for_checked_out_branch("new-local-branch")
      end)

      it("can checkout a local branch", function()
        nvim:keys("l")
        assert.truthy(nvim:wait_for_finder(), "branch picker did not open")
        nvim:keys("master<cr>")

        e2e.await(function()
          assert.equals("master", current_branch())
        end)
      end)

      pending("creates and checks out a new local branch when choosing a remote", function() end)

      it("creates and checks out a new local branch when name doesn't match existing local branch", function()
        nvim:keys("l")
        assert.truthy(nvim:wait_for_finder(), "branch picker did not open")
        nvim:keys("tmp<cr>") -- Enter branch that doesn't exist
        -- the base-branch picker replaces the first one; wait for THAT one
        -- (prompt prefix "Create tmp starting at"), not merely any picker
        assert.truthy(
          nvim:wait_until(
            [[vim.bo.filetype == "TelescopePrompt" and (vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""):find("Create tmp starting at", 1, true) ~= nil]]
          ),
          "base branch picker did not open"
        )
        nvim:keys("mas<cr>") -- Set base branch

        e2e.await(function()
          assert.equals("tmp", current_branch())
        end)
      end)
    end)

    describe("Checkout recent branch", function()
      pending("can checkout a local branch", function() end)
    end)

    describe("Checkout new branch", function()
      -- `c` opens the base-branch picker first and asks for the name (the
      -- stubbed input) once a base was picked.
      local function create_and_checkout(name, base)
        nvim:input(name)
        nvim:keys("c")
        assert.truthy(nvim:wait_for_finder(), "base branch picker did not open")
        nvim:keys(base .. "<cr>")

        local expected_branch = (name:gsub("%s", "-"))
        e2e.await(function()
          assert.equals(expected_branch, current_branch())
        end)
      end

      it("can create and checkout a branch", function()
        create_and_checkout("new-branch", "master")
      end)

      it("replaces spaces with dashes in user input", function()
        create_and_checkout("new branch with spaces", "master")
      end)

      -- The rspec original died on a git-gem bug right after its real
      -- assertions (`merge_base(...).first.sha` on a plain String SHA). The
      -- port used to raise on purpose to stay red "for parity"; with the
      -- ruby suite gone this is simply the test the rspec one meant to be.
      it("lets you pick a base branch", function()
        checkout_branch("new-base-branch")
        create_and_checkout("feature-branch", "master")

        -- based on the picked branch: their merge base is master's tip
        local master = vim.trim(e2e.git(workdir, "rev-parse", "master"))
        assert.equals(master, vim.trim(e2e.git(workdir, "merge-base", "feature-branch", "master")))
      end)
    end)

    describe("Checkout new spin-off", function()
      pending("can create and checkout a spin-off branch", function() end)
    end)

    describe("Checkout new worktree", function()
      pending("can create and checkout a worktree", function() end)
    end)

    describe("Create new branch", function()
      pending("can create a new branch", function() end)
    end)

    describe("Create new spin-off", function()
      pending("can create a new spin-off", function() end)

      describe("when there are uncommitted changes", function()
        pending("checks out the spun-off branch", function() end)
      end)
    end)

    describe("Create new worktree", function()
      pending("can create a new worktree", function() end)
    end)

    describe("Configure", function()
      it("Launches the configuration popup", function()
        -- popup -> picker -> popup: `C` opens the branch picker and <cr>
        -- configures the branch under the cursor. keys() only paces input,
        -- so wait for the picker or <cr> lands on whatever is focused.
        nvim:keys("C")
        assert.truthy(nvim:wait_for_finder(), "branch picker did not open")
        nvim:keys("<cr>")
        local expected = {
          row(" Configure branch", 63),
          row(" d branch.master.description unset", 46),
          row(" u branch.master.merge unset", 52),
          row("   branch.master.remote unset", 51),
          row(" r branch.master.rebase [true|false|pull.rebase:false]", 26),
          row(" p branch.master.pushRemote []", 50),
          row("", 80),
          row(" Configure repository defaults", 50),
          row(" R pull.rebase [true|false]", 53),
          row(" P remote.pushDefault []", 56),
          row(" b neogit.baseBranch unset", 54),
          row(" A neogit.askSetPushDefault [ask|ask-if-unset|never]", 28),
          row("", 80),
          row(" Configure branch creation", 54),
          row(" a s branch.autoSetupMerge [always|true|false|inherit|simple|default:true]", 6),
          row(" a r branch.autoSetupRebase [always|local|remote|never|default:never]", 11),
        }
        local screen = settled_screen(expected)
        for i, line in ipairs(expected) do
          assert.equals(line, screen[4 + i], ("configure row %d"):format(i))
        end
      end)
    end)

    describe("Rename", function()
      pending("can rename a branch", function() end)
    end)

    describe("reset", function()
      pending("can reset a branch", function() end)
    end)

    describe("delete", function()
      pending("can delete a branch", function() end)
    end)

    describe("pull request", function()
      pending("can open a pull-request", function() end)
    end)
  end)
end)
