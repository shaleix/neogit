# Context: neogit

## Terms

### AI Commit

A commit created without opening the commit editor: a **Generator** produces
the message, and the commit is made directly with it. Offered as `m` in the
Commit popup, next to `Commit` (`c`). Belongs to the same family as
**Instant Fixup / Instant Squash** — "instant" actions skip the editor and
execute immediately — but unlike those (whose message is derived mechanically
from an existing commit), AI Commit delegates message creation to a message
source.

Failure semantics: if the message source is unset, errors, returns an empty
message, or exceeds the timeout, the action falls back to the regular
editor-based commit.

### Generator

The message source for AI Commit, in two tiers:

- **Built-in client** (declarative config: `backend`/`url`/`model`/`prompt`):
  an OpenAI-compatible chat/completions caller covering DeepSeek, Ollama,
  LM Studio, vLLM, OpenRouter, and anything else speaking that protocol.
- **Custom generator** (`ai_commit.generator`): user callback receiving
  `done(message)` and the staged context (`files`, truncated `diff`); takes
  precedence over the built-in client and imposes no opinion on how the
  message is produced.

See `docs/adr/0001-builtin-openai-compatible-generator.md` for why the
built-in client exists alongside the callback tier.

### Commit Graph

The lane-based picture of commit ancestry: a column of connected glyphs
(continuing lines, forks, merges) rendered beside commit rows, with
per-lane colors. One Commit Graph spans many rows and is styled by the
same setting everywhere it appears.
_Avoid_: graph lines, decoration, fake graph

### Connector Row

A graph-only row between commit rows carrying the Commit Graph's
continuation and turn glyphs. It holds no commit: it is never selectable,
never previewed, and navigation skips it.
_Avoid_: padding row, empty row

### Recent Commits

The status buffer section listing the most recent commits on HEAD, capped
by `status.recent_commit_count`. Its rows render the same Commit Graph
styling as the Log view.
_Avoid_: log section, history section

### Drop

Removing a commit from history by rewriting it: commits before the target
stay untouched, commits after it are replayed. Triggered on a Recent Commits
row by the Discard key (`x`); dropping a merge commit also removes the
commits it merged in. Distinct from Discard (working-tree changes) and from
revert (an inverse commit that leaves history alone).
_Avoid_: delete commit, remove commit

### Confirm Dialog

The centered, masked yes/no dialog behind every permission prompt: a level
bar (Danger/Warning/Info) titles a panel offering `[y]es` / `[n]o`, where Tab
moves the selection and Enter submits it, y/n jump-select and commit after a
short beat, and Esc answers No. Danger-tinted prompts default to No;
informational ones default to Yes.
_Avoid_: confirm popup, yes/no prompt

### Head Line

The status buffer's single header row for the checked-out worktree: sync
status (divergence counters or the in-sync ✓), repository name, and branch
name — nothing else. While a Refresh Wave is queued or running the sync
status is a spinner: what the row would show is not current until Settled,
and a ✓ read as "in sync" is the one thing on the page that must never be
stale. `<cr>` on it opens the Repository Details.
_Avoid_: head block, HEAD section

### Repository Details

The right-side split opened by `<cr>` on the Head Line: a snapshot of the
repository's reference positions (Head, Merge, Push, Tag, divergence) with
the ahead/behind range diffs rendered inline, commit-view style.
_Avoid_: head popup, status details

### File Tree

A status buffer section's items rendered as a nested directory tree:
foldable directory rows (single-child chains merged into one row) with
nested rows showing only the basename.
_Avoid_: file list, folder view

### Indent Guide

The File Tree's vertical markers linking a directory row to its nested
rows: one two-column block per tree level, the marker in the block's first
column — directly under the parent row's leading glyph — `│` while later
siblings follow, `└` on the last child's own row. The base column under a
section header never carries a marker.
_Avoid_: graph lines (that's Commit Graph), tree connectors

### Section

A titled block of the status buffer that is fed by one part of repository
state: Untracked files, Unstaged changes, Staged changes, Recent Commits,
Stashes, or an in-progress Section such as Rebasing or Merging. A Section
only ever appears whole.
_Avoid_: block, region, list

### File Section

Any of the three Sections that list paths — Untracked files, Unstaged
changes, Staged changes — considered together as "the changes".
_Avoid_: modified files block, file changes section, changes block

### Refresh Wave

One complete refresh of repository state, in which every Section is
recomputed at once. Starting a new wave replaces the one in flight.
_Avoid_: refresh cycle, refresh pass

### Settled

The moment every Section of a Refresh Wave has finished computing,
successfully or not; from then on the buffer shows the wave's result in
full.
_Avoid_: ready, loaded, done

### Repository Discovery

Finding which repository a directory belongs to — its worktree root and
git directories. Every open starts with it; nothing about the repository
is known before it.
_Avoid_: repo detection, repo lookup, rev-parse

### Cold Open

The span from the start of an open until the moment its first Refresh Wave
settles. The first Refresh Wave starts before the window: when it has
already settled, the window opens straight onto its content; otherwise the
banner shows from the start, with a loading line until the first Section is
ready, and the Banner Transition (when enabled) plays throughout.
_Avoid_: first open (session-dependent), startup, splash screen

### Banner Transition

The Cold Open animation that pulses the banner between dimmed and full
gradient colors until the first Refresh Wave settles, then rests on the
final colors — it keeps pulsing while Sections are still arriving under
Progressive Reveal. Never plays when the window opens onto already-settled
content, never on later opens, and never shows without the banner.
_Avoid_: loading banner (that's the in-buffer operation indicator), spinner

### Progressive Reveal

How a slow Cold Open behaves: Sections appear one at a time in their fixed
page order, each as soon as it is ready, instead of all together at
Settled. Content only ever grows at the bottom of the page.
_Avoid_: progressive fill, incremental loading, streaming

### Open Anchor

Where the cursor is placed when the status buffer opens: on the title row
of the first File Section, or of the first Section when there is no File
Section. It is re-applied as Sections arrive under Progressive Reveal,
until the user moves the cursor.
_Avoid_: initial cursor position, cursor home
