-- Lua port of spec/buffers/status_buffer_spec.rb (E2E).
--
-- Parity notes:
--   * rspec's `nvim.screen[n]` is 0-based; this harness is 1-based, so
--     every exact-row expectation below uses ruby_index + 1.
--   * Expected strings are byte-exact copies padded to the 80-column
--     grid (trailing-space counts measured from the ruby source).
--   * Reference baseline (rspec, cli backend, this fork): 27 examples,
--     16 failing / 11 passing. Most of the 16 failed on upstream's row
--     text ("modified   foo"): this fork renders file-tree rows with an
--     icon and line counts, so move_to_line() never found them. Those now
--     target the bare file name and are regular examples. What is left as
--     known_fail is spelled out at each example.
local child_nvim = require("tests.util.child_nvim")
local e2e = require("tests.util.e2e")

local function row(s, trail)
  return s .. (" "):rep(trail)
end

local nvim
local workdir

-- The examples still registered through known_fail assert upstream
-- behavior this fork does not have in the status buffer (hunk-level
-- actions on inline hunks - see each example). They stay pending so `make
-- test` stays green; NEOGIT_E2E_STRICT=1 executes them.
local strict = os.getenv("NEOGIT_E2E_STRICT") ~= nil
local known_fail = strict and it or pending

local function boot(config)
  if nvim then
    nvim:teardown()
  end
  workdir = e2e.repo()
  nvim = child_nvim.new()
  nvim:setup(workdir, config)
end

describe("Status Buffer", function()
  before_each(function()
    boot()
  end)

  after_each(function()
    if nvim then
      nvim:teardown()
      nvim = nil
    end
  end)

  it("renders, raising no errors", function()
    assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
    assert.equals("NeogitStatus", nvim:filetype())
  end)

  describe("with a file that only has a number as the filename", function()
    before_each(function()
      e2e.write_file(workdir, "1", "")
      nvim:refresh()
    end)

    it("renders, raising no errors", function()
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
      assert.equals("NeogitStatus", nvim:filetype())
    end)
  end)

  describe("when a file's mode changes", function()
    before_each(function()
      e2e.write_file(workdir, "test", "")
      e2e.git(workdir, "add", "test")
      e2e.git(workdir, "commit", "-qm", "commit")
      vim.system({ "chmod", "+x", workdir .. "/test" }):wait()
      nvim:refresh()
    end)

    it("renders, raising no errors", function()
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
      assert.equals("NeogitStatus", nvim:filetype())

      -- the mode change is spelled out on the file row
      -- ("  M  󰈔 test 100644 -> 100755")
      assert.truthy(
        table.concat(nvim:screen(), "\n"):find("test 100644 -> 100755", 1, true),
        vim.inspect(nvim:screen())
      )
    end)
  end)

  describe("with disabled mapping and no replacement", function()
    before_each(function()
      boot { mappings = { status = { ["j"] = false }, popup = { ["b"] = false } } }
    end)

    it("renders, raising no errors", function()
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
      assert.equals("NeogitStatus", nvim:filetype())
    end)
  end)

  describe("staging", function()
    describe("with untracked file", function()
      before_each(function()
        e2e.write_file(
          workdir,
          "example.txt",
          "1 foo\n2 foo\n3 foo\n4 foo\n5 foo\n6 foo\n7 foo\n8 foo\n9 foo\n10 foo\n"
        )
        nvim:refresh()
        nvim:move_to_line("example.txt", "Untracked files")
      end)

      it("can stage a file", function()
        nvim:keys("s")
        e2e.await(function()
          local cached = e2e.cached_files(workdir)
          assert.truthy(cached:find("example.txt", 1, true), cached)
        end)
      end)

      -- Not applicable to this fork: hunks are not rendered inline in the
      -- status buffer (<tab> does not expand a file row), and the diff
      -- preview split is read-only. Hunk-level staging lives in the Diff
      -- buffer (git.index.apply); see hunk_spec.lua.
      known_fail("can stage one line", function()
        nvim:keys("<tab>jjjVs")
        nvim:move_to_line("new file")
        nvim:keys("<tab>")
        local screen = nvim:screen()
        assert.equals(row("v  󰸞 Staged changes (1)", 57), screen[9])
        assert.equals(row("v new file   example.txt", 56), screen[10])
        assert.equals(row("  @@ -0,0 +1 @@", 65), screen[11])
        assert.equals(row("  +2 foo", 72), screen[12])
        assert.equals(row("", 80), screen[13])
      end)
    end)
  end)

  describe("staging tracked files", function()
    before_each(function()
      e2e.write_file(workdir, "foo", "original content\n")
      e2e.git(workdir, "add", "foo")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      e2e.write_file(workdir, "foo", "modified content\n")
      nvim:refresh()
    end)

    it("stages an unstaged tracked file", function()
      nvim:move_to_line("foo", "Unstaged changes")
      nvim:keys("s")
      e2e.await(function()
        assert.equals("foo", e2e.cached_files(workdir))
      end)
    end)
  end)

  describe("stage all / stage unstaged", function()
    before_each(function()
      e2e.write_file(workdir, "tracked", "original\n")
      e2e.git(workdir, "add", "tracked")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      e2e.write_file(workdir, "tracked", "modified\n") -- unstaged
      e2e.write_file(workdir, "untracked", "new file\n") -- untracked
      nvim:refresh()
    end)

    it("stages all files with <c-s>", function()
      nvim:keys("<c-s>")
      e2e.await(function()
        local cached = e2e.cached_files(workdir)
        assert.truthy(cached:find("tracked", 1, true), cached)
        assert.truthy(cached:find("untracked", 1, true), cached)
      end)
    end)

    it("stages only unstaged tracked files with S", function()
      nvim:keys("S")
      e2e.await(function()
        assert.equals("tracked", e2e.cached_files(workdir))
        assert.truthy(#e2e.untracked(workdir) > 0)
      end)
    end)
  end)

  describe("unstaging", function()
    before_each(function()
      e2e.write_file(workdir, "foo", "original\n")
      e2e.git(workdir, "add", "foo")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      e2e.write_file(workdir, "foo", "modified\n")
      e2e.git(workdir, "add", "foo")
      nvim:refresh()
    end)

    it("unstages a staged file with u", function()
      nvim:move_to_line("foo", "Staged changes")
      nvim:keys("u")
      e2e.await(function()
        assert.equals("", e2e.cached_files(workdir))
        local changed = e2e.worktree_modified(workdir)
        assert.equals(1, #changed)
        assert.equals("foo", changed[1])
      end)
    end)

    it("unstages everything with U", function()
      nvim:keys("U")
      e2e.await(function()
        assert.equals("", e2e.cached_files(workdir))
        local changed = e2e.worktree_modified(workdir)
        assert.equals(1, #changed)
        assert.equals("foo", changed[1])
      end)
    end)

    it("unstages a visual selection with u", function()
      nvim:move_to_line("foo", "Staged changes")
      nvim:keys("Vu") -- visual line mode, then unstage
      e2e.await(function()
        assert.equals("", e2e.cached_files(workdir))
        local changed = e2e.worktree_modified(workdir)
        assert.equals(1, #changed)
        assert.equals("foo", changed[1])
      end)
    end)
  end)

  describe("discarding", function()
    describe("with unstaged tracked file", function()
      before_each(function()
        e2e.write_file(workdir, "foo", "original\n")
        e2e.git(workdir, "add", "foo")
        e2e.git(workdir, "commit", "-qm", "initial commit")
        e2e.write_file(workdir, "foo", "modified\n")
        nvim:refresh()
      end)

      it("reverts file content to HEAD", function()
        nvim:move_to_line("foo", "Unstaged changes")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals("original\n", e2e.read_file(workdir, "foo"))
          assert.equals(0, #e2e.worktree_modified(workdir))
        end)
      end)
    end)

    describe("with untracked file", function()
      before_each(function()
        e2e.write_file(workdir, "new_file.txt", "brand new\n")
        nvim:refresh()
      end)

      it("deletes the file", function()
        nvim:move_to_line("new_file.txt", "Untracked files")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_file.txt") ~= nil)
        end)
      end)
    end)

    describe("with untracked directory", function()
      before_each(function()
        e2e.write_file(workdir, "new_dir/new_file.txt", "brand new\n")
        nvim:refresh()
      end)

      it("deletes the directory when discarding the section", function()
        nvim:move_to_line("Untracked files")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_dir") ~= nil)
        end)
      end)
    end)

    describe("when staged new file", function()
      before_each(function()
        e2e.write_file(workdir, "new_file.txt", "brand new\n")
        e2e.git(workdir, "add", "new_file.txt")
        nvim:refresh()
      end)

      it("removes it from the index and deletes the file", function()
        nvim:move_to_line("new_file.txt", "Staged changes")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals("", e2e.cached_files(workdir))
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_file.txt") ~= nil)
        end)
      end)
    end)

    describe("when staged new file in a new directory", function()
      before_each(function()
        e2e.write_file(workdir, "new_dir/new_file.txt", "brand new\n")
        e2e.git(workdir, "add", "new_dir/new_file.txt")
        nvim:refresh()
      end)

      it("removes it from the index and deletes the empty directory", function()
        nvim:move_to_line("new_file.txt", "Staged changes")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals("", e2e.cached_files(workdir))
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_dir/new_file.txt") ~= nil)
          assert.equals(false, vim.uv.fs_stat(workdir .. "/new_dir") ~= nil)
        end)
      end)
    end)

    describe("with staged modification", function()
      before_each(function()
        e2e.write_file(workdir, "foo", "original\n")
        e2e.git(workdir, "add", "foo")
        e2e.git(workdir, "commit", "-qm", "initial commit")
        e2e.write_file(workdir, "foo", "modified\n")
        e2e.git(workdir, "add", "foo")
        nvim:refresh()
      end)

      it("reverts file content and unstages it", function()
        nvim:move_to_line("foo", "Staged changes")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals("original\n", e2e.read_file(workdir, "foo"))
          assert.equals("", e2e.cached_files(workdir))
        end)
      end)

      -- Not applicable to this fork: no inline hunks (see "can stage one
      -- line").
      known_fail("discards a staged hunk", function()
        nvim:move_to_line("modified   foo", "Staged changes")
        nvim:keys("<tab>")
        nvim:move_to_line("+modified")
        nvim:confirm(true)
        nvim:keys("x")
        e2e.await(function()
          assert.equals("original\n", e2e.read_file(workdir, "foo"))
          assert.equals("", e2e.cached_files(workdir))
        end)
      end)

      it("discards a visual selection with x", function()
        nvim:move_to_line("foo", "Staged changes")
        nvim:confirm(true)
        nvim:keys("Vx") -- visual line select file header, discard
        e2e.await(function()
          assert.equals("original\n", e2e.read_file(workdir, "foo"))
          assert.equals("", e2e.cached_files(workdir))
        end)
      end)
    end)
  end)

  describe("visual reverse", function()
    before_each(function()
      e2e.write_file(workdir, "foo", "line one\nline two\nline three\n")
      e2e.git(workdir, "add", "foo")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      e2e.write_file(workdir, "foo", "line one\nLINE TWO\nline three\n")
      e2e.git(workdir, "add", "foo")
      nvim:refresh()
    end)

    -- Not applicable to this fork: no inline hunks (see "can stage one
    -- line").
    known_fail("reverses a visual selection of staged lines back into the worktree", function()
      nvim:move_to_line("modified   foo", "Staged changes")
      nvim:keys("<tab>") -- expand hunk
      nvim:move_to_line("+LINE TWO")
      nvim:confirm(true)
      nvim:keys("V-") -- visual line select the addition, then reverse
      e2e.await(function()
        -- Only the addition (+LINE TWO) is reversed - it's removed from the worktree.
        -- The deletion (-line two) was not selected, so "line two" is not restored.
        assert.equals("line one\nline three\n", e2e.read_file(workdir, "foo"))
        assert.equals("foo", e2e.cached_files(workdir))
      end)
    end)
  end)

  describe("untracking", function()
    before_each(function()
      e2e.write_file(workdir, "foo", "tracked content\n")
      e2e.git(workdir, "add", "foo")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      nvim:refresh()
    end)

    it("removes a file from git tracking while keeping it on disk", function()
      nvim:keys("K")
      assert.truthy(nvim:wait_for_finder(), "untrack picker did not open")
      nvim:keys("foo<cr>")
      e2e.await(function()
        assert.is_not["nil"](vim.uv.fs_stat(workdir .. "/foo"))
        assert.equals("", vim.trim(e2e.git(workdir, "ls-files", "foo")))
      end)
    end)
  end)

  describe("reversing", function()
    before_each(function()
      e2e.write_file(workdir, "foo", "original content\n")
      e2e.git(workdir, "add", "foo")
      e2e.git(workdir, "commit", "-qm", "initial commit")
      e2e.write_file(workdir, "foo", "modified content\n")
      e2e.git(workdir, "add", "foo")
      nvim:refresh()
    end)

    it("reverses a staged file back into the working tree", function()
      nvim:move_to_line("foo", "Staged changes")
      nvim:confirm(true)
      nvim:keys("-")
      e2e.await(function()
        assert.equals("original content\n", e2e.read_file(workdir, "foo"))
        assert.equals("foo", e2e.cached_files(workdir))
      end)
    end)

    it("reverses all staged files when cursor is on the section header", function()
      nvim:move_to_line("Staged changes")
      nvim:confirm(true)
      nvim:keys("-")
      e2e.await(function()
        assert.equals("original content\n", e2e.read_file(workdir, "foo"))
        assert.equals("foo", e2e.cached_files(workdir))
      end)
    end)

    -- Not applicable to this fork: no inline hunks (see "can stage one
    -- line").
    known_fail("reverses a staged hunk back into the working tree", function()
      nvim:move_to_line("modified   foo", "Staged changes")
      nvim:keys("<tab>") -- expand hunk
      nvim:move_to_line("+modified content")
      nvim:confirm(true)
      nvim:keys("-")
      e2e.await(function()
        assert.equals("original content\n", e2e.read_file(workdir, "foo"))
        assert.equals("foo", e2e.cached_files(workdir))
      end)
    end)

    it("warns and does nothing when trying to reverse unstaged changes", function()
      e2e.write_file(workdir, "bar", "original bar\n")
      e2e.git(workdir, "add", "bar")
      e2e.git(workdir, "commit", "-qm", "add bar")
      e2e.write_file(workdir, "bar", "modified bar\n")
      nvim:refresh()
      nvim:move_to_line("bar", "Unstaged changes")
      nvim:keys("-")
      assert.equals(0, #nvim:errors(), vim.inspect(nvim:errors()))
      assert.equals("modified bar\n", e2e.read_file(workdir, "bar"))
    end)
  end)

  describe("submodule navigation", function()
    local submodule_path = "deps/nested-submodule"

    local function submodule_source_dir()
      return require("tests.util.util").create_temp_dir("neogit-submodule-source")
    end

    before_each(function()
      local source_dir = submodule_source_dir()
      e2e.git(source_dir, "init", "-q")
      e2e.git(source_dir, "config", "user.email", "test@example.com")
      e2e.git(source_dir, "config", "user.name", "tester")
      e2e.write_file(source_dir, "file.txt", "submodule file\n")
      e2e.git(source_dir, "add", "file.txt")
      e2e.git(source_dir, "commit", "-qm", "Initial submodule commit")

      e2e.git(workdir, "config", "protocol.file.allow", "always")
      local result = vim
        .system({
          "git",
          "-C",
          workdir,
          "-c",
          "protocol.file.allow=always",
          "submodule",
          "add",
          source_dir,
          submodule_path,
        })
        :wait()
      assert(result.code == 0, "failed to add submodule: " .. (result.stderr or ""))
      e2e.git(workdir, "commit", "-qm", "Add submodule")

      local file = assert(io.open(workdir .. "/" .. submodule_path .. "/file.txt", "a"))
      file:write("local change\n")
      file:close()

      -- No `status.register` patch-up here on purpose: the buffer must
      -- learn its submodules through the regular open (the lookups are
      -- keyed by the worktree root, which discovery has settled by then).
      nvim:refresh()
    end)

    it("opens submodule status and returns to the parent repo twice", function()
      local submodule_repo_root = workdir .. "/" .. submodule_path

      local function screen_includes(text)
        local joined = table.concat(nvim:screen(), "\n")
        assert.truthy(joined:find(text, 1, true), "screen missing: " .. text .. "\n" .. joined)
      end

      -- The parent renders the submodule as a file-tree row carrying an
      -- icon and line counts ("└ M  󰳏 nested-submodule  +1  -1
      -- (modified content)"), so match the pieces, not one string.
      local function parent_shows_modified_submodule()
        screen_includes("nested-submodule")
        screen_includes("(modified content)")
      end

      -- First jump and back
      e2e.await(parent_shows_modified_submodule)

      nvim:move_to_line("nested-submodule")
      nvim:keys("<cr>")

      e2e.await(function()
        assert.equals(submodule_repo_root, nvim:fn("getcwd", {}))
        screen_includes("file.txt")
      end)

      nvim:keys("gp")

      e2e.await(function()
        assert.equals(workdir, nvim:fn("getcwd", {}))
        parent_shows_modified_submodule()
      end)

      -- Second jump and back
      nvim:move_to_line("nested-submodule")
      nvim:keys("<cr>")

      e2e.await(function()
        assert.equals(submodule_repo_root, nvim:fn("getcwd", {}))
        screen_includes("file.txt")
      end)

      nvim:keys("gp")

      e2e.await(function()
        assert.equals(workdir, nvim:fn("getcwd", {}))
        parent_shows_modified_submodule()
      end)
    end)
  end)
end)
