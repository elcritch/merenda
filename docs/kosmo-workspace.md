# Kosmo workspace updates

Each Kosmo window owns one `WorkspaceFiles` controller. The file browser and
quick open share its inventory and directory listings. Quick open includes Git's
tracked and non-ignored untracked files; the browser can additionally display
ignored files, empty folders, and Git's deleted paths. Ignored subtrees are listed
on demand rather than recursively indexed.

Scans run on NimKit's shared worker pool. Root changes and filesystem notifications
invalidate older generations, and overlapping requests coalesce into one follow-up
scan. A completed snapshot preserves browser expansion. If you've scrolled in
Quick Open, the same file stays at the top even when files are added or removed
above it. If that file disappears, the list keeps the previous row position as
far as the remaining results allow. The highlighted file stays selected if it
still exists, even when it's off screen.

```mermaid
flowchart TD
  Change[Workspace change] --> Scan[Scan on a background worker]
  Scan --> Current{Generation still current?}
  Current -->|Yes| Snapshot[Publish the shared snapshot]
  Current -->|No| Discard[Discard stale result]
  Snapshot --> Browser[File browser]
  Snapshot --> QuickOpen[Quick open]
```

Use **+** and **−** to zoom the diagram. Scroll or drag to pan, and select
**Fit** to reset the preview. Control-scroll or Command-scroll zooms around
the pointer.

Markdown previews use the same controls for SVG images and `svg` code fences.
Open an `.svg`, `.mmd`, or `.mermaid` file to view it in Kosmo. The preview
toolbar switches between the diagram and its editable source.

Browser refreshes preserve the first visible file and its fractional row offset,
including when files are inserted or removed above it, and keep selections tied
to file paths. If the anchor file disappears, the browser retains the previous
row position and clamps it to the remaining content.

When the file tree has keyboard focus, `j` and `k` move down and up, and `h` and
`l` behave like the left and right arrows to collapse and expand folders. These
unmodified keys remain ordinary text in the file filter. Shifted browser shortcuts
such as `Shift-H` keep their existing behavior.

## Image tabs

Open an image from the file browser, Quick Open, **File > Open**, or a local
image in a Markdown preview. A single click in the browser creates a temporary
preview. Double-click to keep it. Opening the same image again selects its tab.

The toolbar shows dimensions, file type, and size. Use **−** and **+** to zoom,
click the percentage for **100%**, and choose **Fit** to shrink a large image to
the pane. Scroll to inspect a zoomed image. **Reload** reads the file again
after an external change.

Kosmo opens PNG, JPEG, GIF, BMP, QOI, and PPM files. On macOS, Image I/O
also handles WebP, HEIC, HEIF, TIFF, AVIF, and ICO when supported by the
system. Animated images show a still frame. Image tabs are read-only and
accept files up to 128 MiB and 67,108,864 pixels.
SVG files keep their source and diagram views.

## Sticky notes

Choose **File > New Sticky Note** or type `>new sticky` in Quick Open.
Drag the note's header to move it, drag the bottom-right grip to resize it,
and click × to delete it. Notes stay inside the window when it shrinks and
return to their saved place when it grows again.

Right-click the text for editing and formatting commands. Use **⌘B** for
bold, **⌘I** for italic, **⌘U** for underline, and **⌘⇧X** for
strikethrough. Select text first or choose a style before typing. **⌘Z**
and **⌘⇧Z** undo and redo changes in the focused note. On Windows and
Linux, use Ctrl in place of ⌘.

Notes and their formatting belong to the window's first project folder.
Kosmo saves them in the `stickies` folder beside its `config.json`, such as
`~/.config/kosmo/stickies/`, so the project itself stays untouched. Opening
the folder again, in any window, restores its notes.

## Open a tmux session

On a POSIX client, supply a session name to attach to that session, or to create
it if it does not exist yet. Omit the name to create a fresh session that tmux
names. Both forms work locally and over SSH.
Run the command from a Kosmo terminal to open tabs in that window. From another
terminal, Kosmo uses its active window. If Kosmo is closed, it opens a window.

```sh
kosmo --tmux work
kosmo --tmux work --ssh me@devbox
kosmo --tmux --ssh me@devbox
```

The SSH form uses your OpenSSH configuration, including host aliases, keys and
the agent. The host must accept a noninteractive SSH connection and have
`tmux` on its path.

Each pane gets a tab labeled with its session and pane title, such as
`tmux work · 0.0 shell`. Remote tabs show the SSH destination in their tooltip.
Use Kosmo's native scrolling and search to browse up to 10,000 lines of history.
You can select and copy text
from the live screen or scrollback, then paste from the system clipboard using
the usual Kosmo terminal shortcuts. While a tmux tab is selected,
**New Terminal** creates a window in that session.
Right-click a tmux tab and choose **Open tmux tab** to create a window in its
session or reopen one of its hidden panes. Windows created by another tmux
client appear in the tab strip while you continue editing.
Single-pane windows follow the Kosmo viewport size subject to tmux's window
sizing policy. Split panes retain their server layout and appear in separate tabs.

Closing a tab hides that pane in Kosmo. Closing the last tab for a session
detaches it from that Kosmo window. The programs keep running on the server.
Use the session name shown on the tab to reattach later or reveal hidden panes.
If the connection drops, right-click one of its tabs and choose
**Reconnect tmux session**, or attach again from the command line. Either way
the existing tabs refresh with the server's current screen and scrollback.
Reconnecting does not recreate a session that has ended; close its tabs first
to start a new session with the same name.

## File and Git notifications

With the default `monitorsGitStatus = true`, dmon watches workspace roots and Git
metadata. Linked worktrees also watch their external Git directory and common
repository directory. Open buffers outside the browser roots get watch coverage
without adding their folders to the file inventory.

A 100 ms timer delivers queued notifications on the GUI thread; it does not scan
the filesystem itself. Native notifications retain both paths of a rename and
are checked against Git's ignore rules on a background worker. Changes confined
to ignored, untracked paths do not rescan the inventory or refresh the Git Diff
panel; cached browser listings are invalidated so expanded ignored folders can
still update.
Tracked files, including tracked descendants of an ignored directory, Git metadata,
and `.gitignore` changes still invalidate the workspace. Unknown paths, unavailable
Git checks, and notification overflow conservatively request a refresh.
Relevant notifications refresh the shared file inventory and Git decorations and
invalidate Moe's event-driven Git cache. As protection against
missed notifications, a quiet workspace requests the same full refresh two minutes
after its last successfully accepted inventory snapshot. The deadline includes
time spent asleep, so an overdue workspace refreshes promptly after waking. Idle
ticks collect Moe's asynchronous results and repaint changed Git status without
requiring keyboard input. Closing a window removes its subscriptions, while other
windows retain their shared worker and timer threads.

The current dmon 0.5.0 Linux recursive backend has an invalid path concatenation
when watching newly created directories and can assert in its monitor thread.
Kosmo therefore uses a logged three-second polling fallback on Linux until that
dependency is fixed. The same fallback applies if native watch coverage fails or
dmon's 64-watch limit is reached. FreeBSD uses dmon's own snapshot-based backend.

Embedding tools can disable monitoring and call `workspaceFiles.refresh()`
explicitly. `reloadProjectFiles` remains a synchronous compatibility API for
tests and tools; normal quick-open presentation reuses the shared asynchronous
inventory instead of launching another Git listing each time.

## Git process lifetime

File discovery, Git status, find-in-files discovery, and the Git diff panel use
one bounded Git command helper. It drains output while the child runs, limits
commands to ten seconds and output to 128 MiB, and terminates, reaps, and closes
children on cancellation or failure. Filesystem-monitor hooks are disabled for
these commands. Moe's own asynchronous children use the cleanup implementation
from its `fix/git-refresh-lifecycle` branch.

## Split editor state

Split editor panes share Moe's text buffers while keeping their own cursor,
viewport, visual-selection shape and endpoints, and pointer-selection gesture.
Kosmo saves the pane currently projected into Moe before switching to another
pane, including when both panes show the same buffer. Selection endpoints are
clamped when restored after shared text changes.
Native editing commands restore their target pane before reading or changing
Moe state, and buffer activation clears the outgoing selection before a pane
restores its own snapshot.

## Tab layout, diff rendering, and syntax highlighting

Document tab headers update their scroll range during pane layout. Resizing
keeps the selected tab visible and clears stale offsets when all tabs fit.
Layout passes at the same width preserve deliberate horizontal scrolling.

The Git diff comparison toolbar pairs each branch selector with a revision-state
menu. `-` selects the branch tip; `^`, `^2`, and `^3` select first-parent ancestors.
The ending menu also offers `^* Working Tree`, shown as `^*` on the button. Working
Tree follows the checked-out branch; selecting another branch switches the ending
state to its tip. Selecting `^* Working Tree` restores the checked-out branch.

The Git diff panel first prepares sections near the viewport. Once loaded, an
expanded section keeps its text view, selection, highlighting, and layout as it
scrolls out of view. Collapsing a section releases its text view; Expand All loads
every requested section. Large diffs stay collapsed by default above 400 changed
lines or 20 KiB of patch text, and generated files require an explicit request.
Repository patch reads retain their per-file and aggregate byte limits.
Scrolling reuses cached section positions and only prepares newly exposed
sections outside the buffered viewport. Text layout and unchanged headers stay
cached; content changes, disclosure changes, and resizing update section geometry.

The Moe editor worker and NimKit's shared Matter highlighter parse lines up to
1,024 bytes by default, including generated Nim declarations with long `importc`
names. Project builds allow 100,000 regex matching steps per timed probe while
the editor retains its 100 ms soft per-line deadline. Oversized lines and failed
parses remain plain without preventing later independent lines from highlighting.

Builds can override these budgets with `-d:KosmoMatterMaximumLineBytes=N`,
`-d:NimkitMatterMaximumLineBytes=N`, and `-d:MatterTimedRegexStepLimit=N`.
