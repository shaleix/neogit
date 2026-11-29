# 2. Progressive Reveal on the status buffer's Cold Open

Date: 2026-11-29
Status: Accepted (implemented on top of the zero-spawn Cold Open, `.wayfinder/adr/0006`)

## Context

The status buffer shows nothing of the repository until its first Refresh
Wave settles: every Section waits for the slowest one. Measured with a git
process that takes 500ms to start (a stand-in for endpoint-security hooks),
that meant 7.1s of placeholder on the git-CLI backend, and two process
spawns after the move to libgit2-only (`.wayfinder/adr/0005`). The
zero-spawn Cold Open (`.wayfinder/adr/0006`) takes both off the default
path, so an ordinary open now shows the window straight onto settled
content. What still leaves the window on pure placeholder is a Section that
runs a process — the ascii commit graph under `graph_style = "ascii"`, or
discovery where a `GIT_*` environment variable defers it to git — or an
in-process wave slow enough on its own (a very large repository).

## Decision

During a slow Cold Open, Sections are revealed progressively:

- **In page order.** A Section appears only once everything above it is
  Settled or known absent, so content only grows at the bottom of the page
  and never pushes existing rows down.
- **Whole Sections only.** A Section is published when its own computation
  finishes — never mid-computation — as a snapshot that later computation
  cannot leak into.
- **Head Line first.** Nothing is revealed before the Head Line is ready; it
  may appear alone.
- **Gated at 250ms.** A Cold Open whose first wave settles within 250ms of
  its start is left alone: at most one placeholder-to-content render, and
  with the zero-spawn Cold Open the wave usually settles before the window
  exists. The gate is measured from the wave's start and, once open, stays
  open for the rest of the Cold Open.
- **Banner keeps pulsing until Settled.** Visible content is not a signal
  that loading finished.
- **Open Anchor re-applied.** The cursor returns to the first File Section's
  title row as Sections arrive, until the user moves it.
- **Nothing else changes.** Warm refreshes, completion events and callbacks,
  and the final render at Settled are untouched. Visible Sections stay
  interactive; a failed Section counts as settled and never blocks what is
  below it.

Notably **not** decided here: removing the process spawns from the Cold
Open (repository discovery through libgit2, an in-process default graph
style). That is the bigger lever for slow-git environments and is its own
decision, `.wayfinder/adr/0006`; Progressive Reveal is built after it and
covers the cold opens that still wait.

## Consequences

- When a Cold Open does still run a process (the ascii graph, or discovery
  under a `GIT_*` environment variable), the File Sections appear that
  much sooner: the slowest Section's spawn no longer holds them back.
  Measured with the slow-git shim and the ascii graph (one real process
  inside Recent Commits): the Head Line and the File Sections were on
  screen at 341ms and the full page at 647ms; before, the first content
  was the full page, at 634ms.
- What is on screen is what is published: a revealed Section is copied out
  of the wave's working state into `repo.state`, so everything that reads
  repository state (actions, the Repository Details buffer) agrees with
  the buffer during the reveal. A Section still being computed is
  "pending", which the renderer tells apart from "empty" - a clean worktree
  shows "No changes" only once the file Sections have actually settled.
- On a fast machine nothing changes, and the existing cold-open specs stay
  valid — the gate keeps them on the single-render path.
- Sections below a slow one wait for it (Stashes appears only after Recent
  Commits): the price of a page that never jumps.
- Progressive Reveal has no config option; the 250ms gate is an internal
  constant.
