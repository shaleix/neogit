-- libgit2 implementation of git.log: `message`, the `update_recent`
-- refresh task, and the in-process log listing behind git.log.list for the
-- query shapes it can walk (revspec / max-count / order).
local config = require("neogit.config")
local state = require("neogit.lib.state")
local git2 = require("neogit.lib.git2")
local logger = require("neogit.logger")
local ffi = require("ffi")

local M = {}

-- Test hook: how many decoration maps were built (see decorations_for).
M.stats = { decoration_builds = 0 }

local function worktree_root()
  return require("neogit.lib.git").repo.worktree_root
end

---Equivalent of `git log --max-count=1 --format=%s <commit>`.
---@param commit string revspec
---@return string?
function M.message(commit)
  return git2.with_repo(worktree_root(), function(repo)
    local c = git2.commit_of(repo, commit)
    if not c then
      return nil
    end

    return c:summary()
  end)
end

--------------------------------------------------------------------------------
-- update_recent
--------------------------------------------------------------------------------

---Humanized relative date in git's `%cr` format ("2 hours ago",
---"1 year, 3 months ago"), following git's date.c show_date_relative so the
---status UI's post-processing matches byte-for-byte.
local function plural(n, unit)
  if n == 1 then
    return ("1 %s ago"):format(unit)
  end
  return ("%d %ss ago"):format(n, unit)
end

local function relative_date(unix_time)
  local diff = os.time() - unix_time
  if diff < 0 then
    diff = 0
  end

  if diff < 90 then
    return plural(diff, "second")
  end

  local minutes = math.floor((diff + 30) / 60)
  if minutes < 90 then
    return plural(minutes, "minute")
  end

  local hours = math.floor((minutes + 30) / 60)
  if hours < 36 then
    return plural(hours, "hour")
  end

  local days = math.floor((hours + 12) / 24)
  if days < 14 then
    return plural(days, "day")
  elseif days < 70 then
    return plural(math.floor((days + 3) / 7), "week")
  elseif days < 365 then
    return plural(math.floor((days + 15) / 30), "month")
  elseif days < 1825 then
    local totalmonths = math.floor((days * 12 * 2 + 365) / (365 * 2))
    local years = math.floor(totalmonths / 12)
    local months = totalmonths % 12
    if months > 0 then
      return ("%d %s, %d %s ago"):format(
        years,
        years == 1 and "year" or "years",
        months,
        months == 1 and "month" or "months"
      )
    end
    return plural(years, "year")
  else
    return plural(math.floor((days + 183) / 365), "year")
  end
end
M.relative_date = relative_date

---Build a map of commit-oid -> %D-style decoration parts ("HEAD -> x",
---"origin/x", "tag: v1", plain branch names), matching what branch_info
---parses out of `git log --format=%D`.
---
---One sequential pass over the references gives every name and its direct
---target, and resolves the direct ones (an object-database read); the pass
---costs a few ms for thousands of refs. Looking each name up instead costs
---a search in packed-refs and a reference object per ref, which measured
---25x more. Symbolic references resolve through other references, which
---must not look the reference database up under a live iterator: they are
---collected during the pass and resolved after it.
---@param repo table git2.Repository wrapper
---@return table<string, string[]>
local function decoration_map(repo)
  M.stats.decoration_builds = M.stats.decoration_builds + 1
  local lg2 = git2.binding.libgit2()
  local C = lg2.C
  local map = {}

  local function add(hex, entry)
    local entries = map[hex]
    if entries == nil then
      entries = {}
      map[hex] = entries
    end
    entries[#entries + 1] = entry
  end

  -- Reused across every reference: no per-reference allocation on the Lua
  -- side either (a closure and a pcall per reference cost half the build).
  local iter = ffi.new("git_reference_iterator*[1]")
  local ref = ffi.new("git_reference*[1]")
  local object = ffi.new("git_object*[1]")
  local peeled = ffi.new("git_object*[1]")
  local reference = ffi.new("git_reference*[1]")
  local hex_buf = ffi.new("char[41]")

  -- git_object_lookup + git_object_peel(GIT_OBJECT_COMMIT): what
  -- git_reference_peel does for a direct reference. Returns the commit's
  -- hex, or nil when the target peels to no commit (a tag on a blob, a
  -- tree, ...).
  local function peeled_hex(target)
    if C.git_object_lookup(object, repo.repo, target, lg2.GIT_OBJECT.ANY) ~= 0 then
      return nil
    end
    local peeled_ok = C.git_object_peel(peeled, object[0], lg2.GIT_OBJECT.COMMIT) == 0
    C.git_object_free(object[0])
    if not peeled_ok then
      return nil
    end
    C.git_oid_tostr(hex_buf, 41, C.git_object_id(peeled[0]))
    local hex = ffi.string(hex_buf, 40)
    C.git_object_free(peeled[0])
    return hex
  end

  -- The references in iteration order (by name), each with its decoration
  -- and, once resolved, the hex of the commit it points at. The order is
  -- git's %D order, so it is kept through to the map.
  local decorations, hexes = {}, {}
  local symbolic = {}

  local err = C.git_reference_iterator_new(iter, repo.repo)
  if err ~= 0 then
    logger.debug(("[LG2:LOG]: cannot iterate references: %s"):format(git2.git_result(err, "").message))
  else
    -- One sequential pass gives every reference's name and direct target;
    -- looking each name up instead costs a search in packed-refs and a
    -- reference object per reference, which measured 25x more. A direct
    -- reference is resolved right here: that reads the object database
    -- only. A symbolic one resolves through other references, which must
    -- not look the reference database up under a live iterator - those
    -- wait for the iterator to close.
    while C.git_reference_next(ref, iter[0]) == 0 do
      local full = ffi.string(C.git_reference_name(ref[0]))
      local entry
      if full:match("^refs/heads/") or full:match("^refs/remotes/") then
        entry = full:gsub("^refs/[^/]*/", "")
      elseif full:match("^refs/tags/") then
        entry = "tag: " .. full:sub(#"refs/tags/" + 1)
      end

      if entry then
        decorations[#decorations + 1] = entry
        local target = C.git_reference_target(ref[0])
        if target ~= nil then
          hexes[#decorations] = peeled_hex(target)
        else
          symbolic[#symbolic + 1] = { #decorations, full }
        end
      end

      C.git_reference_free(ref[0])
    end
    C.git_reference_iterator_free(iter[0])
  end

  for _, pending in ipairs(symbolic) do
    if C.git_reference_lookup(reference, repo.repo, pending[2]) == 0 then
      if C.git_reference_peel(object, reference[0], lg2.GIT_OBJECT.COMMIT) == 0 then
        C.git_oid_tostr(hex_buf, 41, C.git_object_id(object[0]))
        hexes[pending[1]] = ffi.string(hex_buf, 40)
        C.git_object_free(object[0])
      end
      C.git_reference_free(reference[0])
    end
  end

  for i = 1, #decorations do
    local hex = hexes[i]
    if hex then
      add(hex, decorations[i])
    end
  end

  -- HEAD marker: arrow when on a branch, plain "HEAD" when detached.
  local head_ref = repo:head()
  if head_ref then
    local ok, commit = pcall(function()
      return head_ref:peel_commit()
    end)
    if ok and commit then
      local hex = git2.oid_hex(commit:id().oid)
      map[hex] = map[hex] or {}

      local arrow_branch = nil
      local marker
      if repo:is_head_detached() then
        marker = "HEAD"
      else
        arrow_branch = head_ref:shorthand()
        marker = "HEAD -> " .. arrow_branch
      end
      table.insert(map[hex], 1, marker)

      if arrow_branch then
        -- git's %D shows the arrow form only; drop the plain duplicate
        for i = #map[hex], 2, -1 do
          if map[hex][i] == arrow_branch then
            table.remove(map[hex], i)
          end
        end
      end
    end
  end

  return map
end

---The decoration map for one refresh cycle. The status wave lists the log
---seven times (six in update_branch_information, once for Recent Commits)
---and each listing used to build its own map by resolving every reference
---in the repository - with thousands of refs that was most of the wave. The
---first listing of a cycle builds it; the rest read it.
---
---It lives on the cycle's context, keyed by the repository it describes, so
---the next wave builds anew (refs may have moved) and another repository's
---wave never reads it. A listing outside any cycle builds its own, as
---before.
---@param repo table git2.Repository wrapper
---@param ctx { repo: table?, decorations?: { repo: table, map: table } }?
---@return table<string, string[]>
function M.decorations_for(repo, ctx)
  if ctx == nil then
    return decoration_map(repo)
  end

  local cached = ctx.decorations
  if cached == nil or cached.repo ~= repo then
    cached = { repo = repo, map = decoration_map(repo) }
    ctx.decorations = cached
  end
  return cached.map
end

---update_recent: fill state.recent.items via revwalk + decorations.
---Signature matches the update_* contract plus the per-cycle context.
---
---Failure contract: like the status implementation, every fallible call
---happens before state mutation and raises on failure, so a failed pass
---leaves the previous state intact and the error surfaces as a failed
---refresh task.
---@param repo_state NeogitRepoState
---@param _filter table?
---@param ctx { repo: table? }? per-refresh repository handle
function M.update_recent(repo_state, _filter, ctx)
  local count = config.values.status.recent_commit_count
  if count <= 0 then
    repo_state.recent = { items = {} }
    return
  end

  local order = state.get({ "NeogitMarginPopup", "-order" }, config.values.commit_order)

  git2.run(function()
    -- Failure contract: prove the repository can be opened before mutating
    -- state, so a failed pass leaves the previous state intact.
    local repo = (ctx and ctx.repo) or git2.open_repo(worktree_root(), true)
    if not repo then
      error(("libgit2: cannot open repository at %q"):format(worktree_root()))
    end

    local args = { "--max-count=" .. tostring(count) }
    if order and order ~= "" then
      table.insert(args, "--" .. order .. "-order")
    end

    -- Recent Commits always carry the Commit Graph (Connector Rows
    -- included), dispatched by graph_style like the Log view. The record
    -- listing inside still dispatches through git.log.list, which serves
    -- from this module's revwalk when the query shape is supported: the
    -- unicode style stays zero-spawn, ascii adds one `git log --graph`.
    repo_state.recent = {
      items = require("neogit.lib.git.log").internal.recent_commits(args, true, ctx),
    }
  end)
end

--------------------------------------------------------------------------------
-- log.list (records via revwalk; graph delegated to the shared helpers)
--------------------------------------------------------------------------------

---RFC2822 date like git's %aD/%cD ("Sun, 20 Sep 2026 17:49:39 +0800").
local function rfc2822(time, offset_minutes)
  local utc = os.date("!%a, %d %b %Y %H:%M:%S", time + offset_minutes * 60)
  local sign = offset_minutes < 0 and "-" or "+"
  local abs = math.abs(offset_minutes)
  return ("%s %s%02d%02d"):format(utc, sign, math.floor(abs / 60), abs % 60)
end

---Which option shapes libgit2 can walk in-process; anything else runs
---`git log` instead (see git.log.list).
---A single rev spec ("HEAD", an oid, "@{upstream}") or one range
---("A..B", "..B", "A..") is accepted alongside the known flags.
---@param options string[]
---@param files string[]
---@return boolean
function M.supports(options, files)
  if files and #files > 0 then
    return false
  end

  local specs = 0

  for _, o in ipairs(options or {}) do
    local is_flag = o:match("^%-%-max%-count=%d+$")
      or o:match("^%-%-topo%-order$")
      or o:match("^%-%-date%-order$")
      or o:match("^%-%-reverse$")
      or o == "--all"

    if not is_flag then
      if o:sub(1, 1) == "-" then
        return false
      end

      specs = specs + 1
      if specs > 1 then
        return false
      end
    end
  end

  return true
end

---git's %s/%b from the raw (cached) commit message: subject = folded first
---paragraph, body = remainder after the first blank line. NB: the CLI
---record pipeline strips newlines from the body entirely (NUL/NL handling
---joins the lines without a separator) - mirror that, or multi-line body
---text reaches nvim_buf_set_lines and freezes the log view.
local function subject_and_body(raw)
  local head, rest = raw:match("^(.-)\n\n(.*)$")
  if not head then
    head, rest = raw, nil
  end

  local subject = (head:gsub("\n", " ")):gsub("%s+$", "")
  local body = rest and (rest:gsub("^%s+", "")):gsub("[\n\r]", "") or ""
  return subject, body
end

---Abbreviated-OID length of one repository: git's own auto-sizing, read
---from HEAD's short id in-process. Cached per repository - the object
---database decides it, and one session can serve several repositories.
---(A util.memoize wrapper keys on the editor's cwd instead, and handed the
---first repository's length to every other repository opened from it.)
local abbrev_lengths = {}

---@param key string identifies the repository (its git directory)
---@param repo table git2.Repository wrapper
---@return number
local function abbrev_length(key, repo)
  local cached = abbrev_lengths[key]
  if cached then
    return cached
  end

  local lg2 = git2.binding.libgit2()
  local out = lg2.git_buf()
  local commit = git2.commit_of(repo, "HEAD")
  if not commit then
    -- an unborn HEAD has nothing to measure: ask again once there is
    return 7
  end

  local ok = pcall(function()
    lg2.C.git_object_short_id(out, ffi.cast("const git_object*", commit.commit))
  end)
  if not ok then
    return 7
  end

  local len = tonumber(out[0].size) or 0
  lg2.C.git_buf_dispose(out)
  len = len > 0 and len or 7
  abbrev_lengths[key] = len
  return len
end

---Length of this repository's abbreviated OIDs (the repository behind the
---global git.repo pointer).
---@return number
function M.abbrev_size()
  return git2.with_repo(worktree_root(), function(repo)
    return abbrev_length(repo.path, repo)
  end) or 7
end

---The revwalk itself, on an open repository. `ctx` carries the cycle's
---decoration map (see decorations_for).
---@param repo table git2.Repository wrapper
---@param count integer?
---@param order string
---@param reverse boolean
---@param all boolean
---@param revspec string?
---@param ctx table?
---@return CommitLogEntry[]
local function walk(repo, count, order, reverse, all, revspec, ctx)
  local out = {}

  git2.run(function()
    local lg2 = git2.binding.libgit2()
    local lg2C = lg2.C
    local git2mod = git2.binding.git2()

    local walker = repo:walker()
    if order == "date" then
      walker:sort(false, true, false)
    else
      walker:sort(true, false, false)
    end

    local function oid_of(spec)
      local hex = git2.oid_of(repo, spec)
      return hex and git2mod.ObjectId.from_string(hex)
    end

    if revspec then
      local left, right = revspec:match("^(.*)%.%.(.*)$")
      if left or right then
        -- "A..B": reachable from B, hiding A's history; empty sides mean HEAD
        local push_oid = oid_of(right ~= "" and right or "HEAD")
        local hide_oid = oid_of(left ~= "" and left or "HEAD")

        if push_oid then
          walker:push(push_oid)
        end
        if hide_oid then
          walker:hide(hide_oid)
        end
      else
        local push_oid = oid_of(revspec)
        if push_oid then
          walker:push(push_oid)
        end
      end
    elseif all then
      walker:push_glob("*")
    else
      walker:push_head()
    end

    local decorations = M.decorations_for(repo, ctx)
    -- the repository being walked, not whatever the global pointer names
    local abbrev = abbrev_length(repo.path, repo)

    -- Hot loop: raw C iteration, no per-commit wrapper objects/ffi.gc.
    local oid_buf = ffi.new("git_oid[1]")
    local commit_out = ffi.new("git_commit*[1]")

    while count == nil or #out < count do
      if lg2C.git_revwalk_next(oid_buf, walker.revwalk) ~= 0 then
        break
      end
      if lg2C.git_commit_lookup(commit_out, repo.repo, oid_buf) ~= 0 then
        break
      end

      local ccommit = commit_out[0]
      local hex = git2.oid_hex(oid_buf)

      local a_sig = lg2C.git_commit_author(ccommit)
      local c_sig = lg2C.git_commit_committer(ccommit)

      local parents = {}
      local nparents = tonumber(lg2C.git_commit_parentcount(ccommit)) or 0
      for i = 0, nparents - 1 do
        parents[#parents + 1] = git2.oid_hex(lg2C.git_commit_parent_id(ccommit, i))
      end

      local subject, body = subject_and_body(ffi.string(lg2C.git_commit_message(ccommit)))
      local c_time = tonumber(c_sig.when.time) or 0
      local c_offset = tonumber(c_sig.when.offset) or 0

      out[#out + 1] = {
        oid = hex,
        abbreviated_commit = hex:sub(1, abbrev),
        parent = table.concat(parents, " "),
        abbreviated_parent = table.concat(
          vim.tbl_map(function(p)
            return p:sub(1, abbrev)
          end, parents),
          " "
        ),
        author_name = ffi.string(a_sig.name),
        author_email = ffi.string(a_sig.email),
        committer_name = ffi.string(c_sig.name),
        committer_email = ffi.string(c_sig.email),
        author_date = rfc2822(tonumber(a_sig.when.time) or 0, tonumber(a_sig.when.offset) or 0),
        committer_date = rfc2822(c_time, c_offset),
        log_date = rfc2822(c_time, c_offset),
        rel_date = relative_date(c_time),
        unix_date = c_time,
        ref_name = table.concat(decorations[hex] or {}, ", "),
        subject = subject,
        body = body,
      }

      lg2C.git_commit_free(ccommit)
    end
  end)

  if reverse then
    local flipped = {}
    for i = #out, 1, -1 do
      flipped[#flipped + 1] = out[i]
    end
    out = flipped
  end

  return out
end

---@param options string[]
---@param graph? table
---@param files string[]
---@param graph_color? boolean
---@param ctx table? per-refresh context: the cycle's repository handle and
---(lazily) its decoration map. nil outside a refresh cycle.
---@return CommitLogEntry[]
function M.list(options, graph, files, graph_color, ctx)
  local log = require("neogit.lib.git.log")

  local count, order, reverse, all = nil, "topo", false, false
  local revspec = nil
  for _, o in ipairs(options or {}) do
    local n = o:match("^%-%-max%-count=(%d+)$")
    if n then
      count = tonumber(n)
    elseif o == "--date-order" then
      order = "date"
    elseif o == "--topo-order" then
      order = "topo"
    elseif o == "--reverse" then
      reverse = true
    elseif o == "--all" then
      all = true
    elseif o:sub(1, 1) ~= "-" then
      revspec = o
    end
  end

  -- Inside a refresh cycle, walk on the cycle's repository handle (it is
  -- this repository's wave, whatever the global git.repo pointer names).
  -- Otherwise open the repository as before.
  local records
  if ctx and ctx.repo then
    records = walk(ctx.repo, count, order, reverse, all, revspec, ctx)
  else
    records = git2.with_repo(worktree_root(), function(repo)
      return walk(repo, count, order, reverse, all, revspec, ctx)
    end)
  end

  if records == nil then
    -- repository open failed (logged in git2.open_repo): return nil so
    -- git.log.list runs `git log` instead of silently serving an empty
    -- log view
    return nil
  end

  if vim.tbl_isempty(records) then
    return {}
  end

  local g = {}
  if graph then
    g = log.internal.graph_rows(options, files, records, graph_color)
  end

  return log.internal.parse_log(records, g)
end

return M
