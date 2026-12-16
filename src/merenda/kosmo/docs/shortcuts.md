# Kosmo keyboard shortcuts

Kosmo combines a native GUI with Moe's Vim-style editor. Its shortcut system
needs to let both styles work without making either surprising:

- A GUI user should get the editing and application shortcuts their platform
  normally uses.
- A Vim user should be able to send the usual control-key commands to Moe.
- Every application shortcut should be visible, configurable, and available
  from a menu when a desktop or window manager owns its key.

This document records the implemented shortcut registry, profiles, and input
routing system. It also keeps the reasoning behind the design, so that adding
a command does not reintroduce a conflict between native editing and Moe.

## Terms

Kosmo and NimKit currently distinguish these modifier concepts:

| Name in this document | macOS key | Windows/Linux key | Current NimKit modifier |
| --- | --- | --- | --- |
| `Shortcut` | Command | Control | `shortcutModifiers()` |
| `Command` | Command | Super / Windows (system) | `kmCommand` |
| `Ctrl` | Control | Control | `kmControl` |
| `Alt` | Option | Alt | `kmOption` |

The native backend maps the platform's system modifier to `kmCommand`. Thus a
binding written as `cmd-p` means Command-P on macOS and Super/Windows-P on
other supported platforms. Settings and menus display the resolved physical
modifier for the active profile.

`Shortcut` is the conventional application modifier. It is Command on macOS
and Control on Windows and Linux. Registry defaults use the symbolic
`primary` modifier so profile changes consistently affect every application
action.

## Shortcut registry and defaults

### Kosmo commands

The action registry is the single source for menu actions, the Settings list,
the window key-binding table, and JSON overrides. A two-key entry is a
sequence: press and release the first chord, then press the second. The table
uses `primary`; Settings and menus show its resolved physical spelling.

| Shortcut | Action | Notes |
| --- | --- | --- |
| `primary-O` | Open file | |
| `primary-S` | Save active tab | |
| `primary-W` | Close active tab | `Ctrl-F4` is also available on Windows and Linux. |
| `primary-Shift-W` | Close application window | |
| `primary-Q` | Quit Kosmo | |
| `primary-Shift-[` / `primary-Shift-]` | Previous / next tab | `gT` / `gt` remain Moe tab commands. |
| `primary-Shift-E` / `primary-Shift-F` | Show and focus Files / Find in Files | |
| `primary-Alt-Shift-F` | Replace in Files | Expands replacement controls; `primary-Shift-F` returns to search only. |
| `primary-P` | Quick Open | Type `>` to search commands. |
| `primary-Shift-T` | New terminal tab | |
| `primary-Shift-D` | Show Git diff tab | |
| `primary-Shift-H` | Show GitHub issues and PRs | In Files, focus a project root to open its repository. |
| `primary-Shift-K` | Show agent sessions | Start or resume Claude Code and Codex chats, expand commands, and inspect edits. |
| `primary-1` through `primary-8` | Focus panel 1 through 8 | Panel 1 is the file browser; editor panels follow in split-tree order, with top or left panes first. |
| `F5` | Focus tool toolbar | Toggles keyboard focus between the focused tool's content and its toolbar controls. macOS also binds `Command-Control-T`, avoiding the fn-key row. |
| `F6` | Open Link with Hints | Overlays markers on visible URLs; typing a marker's label opens it. macOS also binds `Command-Control-E`. |
| `Shift-F6` | Open File with Hints | Overlays markers on visible file locations (including `path:line` and Nim's `path(line, col)`); selecting one opens it in the editor. macOS also binds `Command-Control-Shift-E`. |
| `Alt-F6` | Copy Word with Hints | Overlays markers on visible words; selecting one copies it to the clipboard. macOS also binds `Command-Control-W`. |
| `Ctrl-F6` | Copy Hash with Hints | Overlays markers on visible lowercase hexadecimal hashes; selecting one copies it. macOS also binds `Command-Control-H`. |
| `Ctrl-Shift-F6` | Insert into Terminal with Hints | From a focused terminal, overlays markers on visible file locations; selecting one types it into the terminal. macOS also binds `Command-Control-P`. |
| `primary-Shift-M` | Toggle Markdown source | Switches the selected Markdown tab between preview and source editing. |

The scoped Vim pane commands are described below. They are handled only by a
focused Kosmo editor in the applicable Moe mode; they are not global window
bindings.

### Running commands in Quick Open

Press `primary-P` and type `>` to list Kosmo commands with their current
shortcuts. Type part of a name, such as `>split`, or an action identifier such
as `>kosmo.newFile`. Use the arrow keys and Enter, or click a command. Quick
Open restores focus before running it, so `>Select All` selects text in the
editor you came from.

Delete the leading `>` to search files again with your previous regular
expression setting. Escape closes Quick Open without running a command.

### Menus supplied by the application shell

The standard NimKit menus expose the following conventional bindings. Kosmo
routes Settings to its own settings window and routes edit actions through the
semantic editor bridge when a Kosmo editor is focused.

| Shortcut | Menu action |
| --- | --- |
| `Shortcut-,` | Kosmo Settings |
| `Shortcut-H` | Hide Kosmo |
| `Shortcut-Alt-H` | Hide other applications |
| `Shortcut-Q` | Quit |
| `Shortcut-Shift-W` | Close window |
| `Shortcut-Z` / `Shortcut-Shift-Z` | Undo / redo |
| `Shortcut-X`, `Shortcut-C`, `Shortcut-V` | Cut, copy, paste |
| `Shortcut-A` | Select all |

The File menu is populated from the same registry, so Open, Save, Quick Open,
New Terminal, Show Git Diff, and Close Tab show the resolved key equivalents
rather than separate hard-coded shortcuts.

Editor search uses `Shortcut-F`; `Shortcut-Alt-F` opens it with replacement
expanded. A disclosure chevron toggles replacement without clearing either field.
`Shortcut-F` always collapses replacement and focuses the search field, including
when a replacement field is already focused. Markdown, Git diff, GitHub, and terminal
search remain search-only.

The standard Edit menu is a responder-chain facility. Kosmo bridges its Copy,
Cut, Paste, Select All, Undo, and Redo commands to the focused content. Markdown,
GitHub, Git diff summaries and individual hunks, Help, and Command Output support
Copy and Select All. Editable text views and search fields also support Cut,
Paste, Undo, and Redo. Read-only documents consume unsupported edits so they
cannot change a hidden editor buffer. When a Moe editor is focused, the bridge
uses its current selection, synchronizes the system clipboard and Moe registers,
and preserves Moe's undo transactions without injecting synthetic keys.

### Moe editor input

Outside of a registered Kosmo shortcut, an editor pane forwards the input to
Moe. Its normal Vim-style input therefore remains active, including `v`, `V`,
and `Ctrl-V` for visual selections and Moe's normal-mode `Ctrl` commands.
`Tab` and `Shift-Tab` follow the same rule in Insert and Replace modes, so Moe
handles indentation instead of Kosmo moving focus to another panel. In Normal
mode, they remain available for Kosmo's focus traversal.

Mode-aware routing makes that decision explicit. The selected editor input
policy determines whether a conflicting chord is dispatched to the semantic
native-edit bridge or forwarded to Moe.

Kosmo also provides an optional **Force input mode** setting on the Shortcuts
page. It is off by default. When enabled, editable buffers remain in Moe's
Input mode, while `Ctrl-O` still opens Moe's command line for commands that
need it.

## Configuration and Settings

Kosmo loads application shortcut overrides from its configuration directory:

```text
<config-dir>/kosmo/keybindings.json
```

The file accepts either a legacy flat JSON object or a structured object. In
both forms a binding value is a shortcut string, an array of alternative
strings, or `null` to disable the command. Whitespace separates chords in a
sequence.

```json
{
  "kosmo.quickOpen": ["cmd-p", "ctrl-p"],
  "kosmo.nextTab": "ctrl-w ctrl-j",
  "kosmo.previousTab": null
}
```

The parser accepts `cmd`/`command`, `ctrl`/`control`, `option`/`alt`, `shift`,
and `super`, as well as the profile-aware symbolic `primary`, `control`, and
`alternate` spellings. `cmd` retains its existing system-modifier meaning for
backward compatibility.

Every registered Kosmo action can be overridden, including menu actions and
native editing actions. The original command IDs remain valid, including:

```text
kosmo.newTerminal
kosmo.showTerminal
kosmo.showGitDiff
kosmo.showGitHub
kosmo.save
kosmo.closeTab
kosmo.quit
kosmo.previousTab
kosmo.nextTab
kosmo.splitHorizontal
kosmo.splitVertical
kosmo.showFileExplorer
kosmo.findInFiles
kosmo.replaceInFiles
kosmo.quickOpen
kosmo.focusPanel1 ... kosmo.focusPanel8
```

An override replaces all defaults for that command. Invalid sequences, unknown
command IDs, duplicates, and prefix ambiguities leave the existing command
unchanged and are reported in Kosmo's status area.

The structured form additionally selects the shortcut profile and editor input
policy:

```json
{
  "profile": "macos",
  "editorInput": "hybrid",
  "bindings": {
    "kosmo.openFile": "primary-o",
    "kosmo.save": "primary-s",
    "kosmo.closeTab": "primary-w",
    "kosmo.quickOpen": "primary-p"
  }
}
```

The flat form is interpreted as bindings over the platform's default profile
(`macos` on macOS, `platform` elsewhere) and the `hybrid` input policy.
Existing flat overrides for split commands remain valid. On Linux or Windows,
`primary-o` in the `macos` profile resolves to
`Super-O`/`Windows-O`; on macOS it resolves to `Command-O`.

The Shortcuts page in Kosmo Settings has selectors for **Shortcut profile**
(`platform` or `macos`) and **Editor input** (`hybrid`, `vim`, or `native`),
as well as an optional **Force input mode** checkbox, followed by a read-only
list of the resolved action bindings. Changing a control applies the choice
immediately; the list and menu key equivalents then show the physical
shortcuts for that choice.

## Profiles and input policies

A complete setup has two independent choices:

1. A **shortcut profile** selects the modifiers used for application commands.
2. An **editor input policy** decides whether a conflicting key is handled by
   the GUI or sent to Moe.

Keeping the choices independent lets a Vim user select their preferred
application key layout without giving up Vim input.

### Shortcut profiles

| Profile | Default platform | Primary application modifier | Purpose |
| --- | --- | --- | --- |
| `platform` | Windows and Linux | Command on macOS; Control elsewhere | Conventional application bindings for the host platform. |
| `macos` | macOS | Command on macOS; Super/Windows on other platforms | A Mac-style application layout. It is selectable on every platform. |

`macos` is the default profile on macOS and an explicit opt-in on Linux and
Windows. Outside macOS it provides the same modifier layout using the system
key: `Command-P` becomes `Super-P`/`Windows-P`, `Command-S` becomes `Super-S`,
and so on. This is useful with window managers that leave those chords
available and for users who prefer Command-style copy, paste, save, and other
application shortcuts. It must never be the only way to reach an action: a
desktop environment, window manager, or Windows itself may reserve a system-key
chord before Kosmo sees it.

Vim behavior is an editor input policy, not a shortcut profile. A user can pair
any input policy with either shortcut profile. In particular, a Linux user
can select `macos` for Super-based application commands and `vim` or `hybrid`
for Moe input.

The profile should define symbolic modifiers rather than make every default
binding choose a physical key:

| Symbolic modifier | `platform` | `macos` |
| --- | --- | --- |
| `primary` | Command on macOS; Control elsewhere | Command on macOS; Super/Windows elsewhere |
| `control` | Control | Control |
| `alternate` | Option/Alt | Option/Alt |

The existing `cmd` spelling stays valid for backward compatibility. New
configuration should prefer `primary` for normal application actions and
`control` when it intentionally requires the physical Control key.

### Editor input policies

| Policy | GUI receives | Moe receives | Best for |
| --- | --- | --- | --- |
| `vim` | Explicit, non-conflicting application bindings | All editor input; Kosmo fulfills Moe's pane requests | Users who want terminal-like Vim behavior. |
| `native` | Conventional editing and application bindings in every editor mode | Only unbound input | A forced normal-editor experience. |
| `hybrid` | Conventional primary editing in Insert mode and GUI selection contexts | Normal-mode input and reserved Insert-mode `Ctrl` commands; Kosmo fulfills Moe's pane requests | Users who use both the GUI and Vim modes. |

`hybrid` is the default for Kosmo. In its normal-editor
contexts, `primary-X/C/V/A/Z`, `primary-Shift-Z` or `primary-Y`, `primary-S`,
and the other registered application bindings perform their native actions.
In Normal mode, physical `Ctrl` chords stay available to Moe, including the
`Ctrl-W` pane namespace. The
policy is selected in Settings and can be paired with either profile; there is
no single choice that works for every Vim user.

Hybrid routing is a deliberate per-command matrix rather than a blanket rule
that the GUI owns every key in Insert mode. Routing must consider both the
first responder and Moe's mode. `Ctrl-W` in Moe Normal mode starts a pane
command; in Insert mode it retains Vim's delete-previous-word behavior. A
terminal, sidebar, dialog, or unrelated view must not lose `Ctrl-W` merely
because an editor shortcut uses the same prefix. When the `platform` profile
makes `primary-W` physical Control-W on Windows or Linux, the input policy
resolves the conflict according to that context.

Native Copy, Cut, Paste, Select All, Undo, and Redo are semantic editor
operations, not synthetic Moe key presses. GUI Copy/Cut use the active
GUI/Moe selection, update the system clipboard and Moe's registers
consistently, and preserve undo transaction boundaries.

### Vim pane integration

Kosmo's GUI concepts do not correspond one-to-one with Vim's names:

| Kosmo concept | Closest Vim concept |
| --- | --- |
| Editor panel or split | Window |
| Document tab backed by Moe | Buffer |
| Native application window | No single direct equivalent |

The `Ctrl-W` namespace manages editor panels and includes the visible Files or
Find sidebar in horizontal focus navigation. Kosmo
supports the Vim spelling with an unmodified second key and, where Vim
supports it, the equivalent control-key spelling:

| Vim input | Kosmo action |
| --- | --- |
| `Ctrl-W s` / `Ctrl-W Ctrl-S` | Split below and show the same buffer. |
| `Ctrl-W v` / `Ctrl-W Ctrl-V` | Split right and show the same buffer. |
| `Ctrl-W n` / `Ctrl-W Ctrl-N` | Create an empty buffer in a new split below. |
| `Ctrl-W w` / `Ctrl-W Ctrl-W` | Focus the next editor panel. This is Vim behavior; it is **not** Close Tab. |
| `Ctrl-W h/j/k/l` or `Ctrl-W` followed by an arrow | Focus the panel to the left/below/above/right; horizontal movement includes the visible sidebar. |
| `Ctrl-W c` | Close the current panel, subject to safe-close checks. |
| `Ctrl-W +`, `-`, `<`, `>`, `=` | Resize or equalize editor panels. |
| `gt` / `gT` | Select the next / previous document tab. |

Kosmo does not assign an established Vim sequence a different meaning. In
particular, closing a document tab remains an application or buffer operation,
rather than a `Ctrl-W` pane operation. Close Tab uses `primary-W`; on Windows
and Linux `Ctrl-F4` is the reliable fallback when the active input policy
reserves physical `Ctrl-W` for Moe.

The implementation recognizes these commands at the focused Kosmo
editor boundary in the applicable Moe mode, at a focused Markdown preview,
and in a terminal using Hybrid input.
From the leftmost editor pane, `Ctrl-W h` focuses the currently selected Files or
Find sidebar tab. Within the sidebar, `Ctrl-W l` focuses the nearest editor pane
to its right, preferring the topmost pane when several share that edge. Control
continuations and the left/right arrow aliases work there too. Search queries,
replacement text, and the selected sidebar tab are preserved; collapsed sidebars
stay hidden. Sidebar pane prefixes cancel when focus or the active window changes.
Markdown previews use the same pane parser and semantic dock operations,
including `Ctrl-W n` to create an empty-buffer split. It deliberately does not
install a window-wide `Ctrl-W` prefix: dialogs, unrelated controls,
and Raw terminals keep their own input. Moe receives unclaimed editor input,
and runtime Moe mappings for Ctrl-W take precedence over the default pane
bridge. Moe's dispatched window results also use Kosmo's pane operations, so
a mapping such as `:nmap C-y window-new` creates a native Kosmo pane.
For a single-key Ctrl-W override, use a key-sequence mapping such as
`:nnoremap C-w C-w n`. Moe currently gives its built-in Ctrl-W sequences
precedence over a bare command mapped to Ctrl-W, such as
`:nmap C-w window-new`; changing that precedence needs a separate upstream fix.

A macro or key-sequence mapping stops when it requests a native tab or pane
action. Remaining keys in that replay are discarded so they cannot edit the
source buffer while Kosmo opens the destination. Enter further edits after
the tab or pane opens.

Ex commands use the same dock: `:split` (`:sp`) splits below, `:vsplit` (`:vs`)
splits right, and either accepts a filename resolved from the editor's working
directory. `:new` and `:vnew` create empty-buffer panes. `:q` closes the current
document tab and removes its pane when empty; a shared buffer stays open in
its other panes. `:q!` discards an unshared buffer's unsaved changes.

`:help` opens a reusable Markdown tab. `:config` and mappings to
`mode_switch config` open a reusable interactive Config tab, retaining its
selection and edits across tab or pane switches without an internal Moe split.

Within focused Markdown, GitHub and Git diff readers, arrow keys scroll smoothly
by four lines. `Page Up`/`Page Down` scroll by a page and `Space` by one quarter
of the visible height. This is shared NimKit scroll-container behavior; editable
text keeps its normal cursor and selection keys.

In Markdown readers, `j` and `k` select the next or previous visible heading or
paragraph and reveal it. Enter toggles the selected heading's section, or the
containing section when a paragraph is selected. Collapsing a section keeps its
heading selected and skips its hidden paragraphs and nested headings during
navigation. Modified keys retain their normal application and text-selection
behavior.

`Command-W` must remain a complete, immediate close command; it must never be
a sequence prefix. Kosmo should not define `Command-W Command-W`,
`Command-W Command-S`, or similar bindings. GUI-oriented split commands should
instead remain visible in menus and accept independent configurable shortcuts.

### Terminal input policies

Terminal input is independent of Moe's editor input policy and the application
shortcut profile. Kosmo Settings → Terminal has a **Terminal input** selector:

| Policy | Terminal behavior |
| --- | --- |
| **Hybrid** (default) | Ctrl-W starts a pane command. Linux/Windows Ctrl-C copies the selection and Ctrl-V pastes. Other Control input reaches the terminal. |
| **Raw shortcuts** | Control keys go directly to the terminal, including Ctrl-W, Ctrl-C, Ctrl-V and Ctrl-backslash. |

In Hybrid mode, `Ctrl-\` quotes the next shortcut. `Ctrl-\ Ctrl-C` sends a
literal interrupt, and `Ctrl-\ Ctrl-V` sends Control-V. For a pane chord,
`Ctrl-\ Ctrl-W v` sends Control-W followed by `v`; the Control continuation
spelling, such as `Ctrl-\ Ctrl-W Ctrl-V`, is also forwarded intact.
`Ctrl-\ Ctrl-\` sends literal Control-backslash. Escape cancels a pending
prefix. An unknown Ctrl-W continuation forwards both keys in order; changing
focus or input policy cancels any unfinished prefix.

On macOS, Control-C continues to reach the terminal directly, while Command-C
and Command-V keep their clipboard behavior. Raw mode retains Command
shortcuts on macOS and non-Control application commands on other platforms.
Hybrid clipboard interception applies on Linux and Windows regardless of the
chosen application shortcut profile. Copy without a selection does nothing;
use `Ctrl-\ Ctrl-C` when an interrupt is intended.

Changing Terminal input updates current terminals in every Kosmo window and
new terminals immediately. Kosmo persists the setting in
`~/.config/kosmo/config.json` as `"terminalInput": "hybrid"` or `"raw"`.

Kosmo Settings → Terminal also offers **Prefer panes not displaying terminals for
editor tabs**, enabled by default. When the active pane displays a terminal, new
editor tabs use another pane in the same window that is not displaying a terminal,
if available. Otherwise, they use the active pane. Disable the option to always use
the active pane. The choice is saved as `preferEditorPanes` in
`config.json`.
Missing or unrecognized values use Hybrid.

### Platform close behavior

Close-tab and close-window commands have distinct defaults. `Ctrl-Shift-W`
must not be repurposed as Close Tab merely because a Vim policy reserves
Control-W:

| Platform and policy | Close document tab | Close application window |
| --- | --- | --- |
| macOS | `Command-W` | `Command-Shift-W` |
| Windows/Linux, `platform` with native routing | `Ctrl-W`; also `Ctrl-F4` | `Ctrl-Shift-W`; also `Alt-F4` |
| Windows/Linux, `platform` with Vim routing in Normal mode | `Ctrl-F4` | `Ctrl-Shift-W`; also `Alt-F4` |
| Windows/Linux, optional `macos` profile | `Super-W`/`Windows-W`; also `Ctrl-F4` | `Super-Shift-W`/`Windows-Shift-W`; also `Alt-F4` |

On Windows, `Ctrl-F4` is a conventional close-document or close-tab command.
It is also common in cross-platform tabbed applications on Linux, making it a
better Vim-policy fallback than changing `Ctrl-Shift-W` to mean Close Tab.
Every close action must remain available from the menu and command palette in
case a system or window manager consumes its key. `Alt-F4` in the table is the
system or window-manager close path; Kosmo need not register a duplicate
binding when the backend already supplies it.

### Profile-aware defaults

The defaults are expressed once in terms of `primary`, with
the physical spelling shown by the active profile:

| Action | Default binding |
| --- | --- |
| Open | `primary-O` |
| Quick Open | `primary-P` |
| Save | `primary-S` |
| Close tab | `primary-W`; also `Ctrl-F4` on Windows/Linux |
| Close window | `primary-Shift-W`; also `Alt-F4` on Windows/Linux |
| Quit | `primary-Q` |
| New terminal | `primary-Shift-T` |
| Show terminal | `primary-J` |
| Show Git diff | `primary-Shift-D` |
| Show GitHub issues and PRs | `primary-Shift-H` |
| Show agent sessions | `primary-Shift-K` |
| Previous / next tab | `primary-Shift-[` / `primary-Shift-]`; also `gt` / `gT` through Moe |
| Files / Find in Files | `primary-Shift-E` / `primary-Shift-F` |
| Focus panel | `primary-1` through `primary-8` |
| Focus tool toolbar | `F5`, plus `Command-Control-T` on macOS |
| Open Link with Hints | `F6`, plus `Command-Control-E` on macOS |
| Open File with Hints | `Shift-F6`, plus `Command-Control-Shift-E` on macOS |
| Copy Word with Hints | `Alt-F6`, plus `Command-Control-W` on macOS |
| Copy Hash with Hints | `Ctrl-F6`, plus `Command-Control-H` on macOS |
| Insert into Terminal with Hints | `Ctrl-Shift-F6`, plus `Command-Control-P` on macOS |
| Toggle Markdown source | `primary-Shift-M` |
| Split below / right | `Ctrl-W s` / `Ctrl-W v` in Vim routing, with their control-key aliases; configurable GUI alternatives otherwise |

**Show terminal** focuses an existing terminal tab, including a hidden tab or
one in a detached window. If none is open, it opens a terminal in the nearest
pane to the active pane's right, creating a right split when needed.
**New terminal** always opens an additional terminal in the active pane.

The registry removes the former accidental difference between Save, Quick
Open, tab navigation, and the File menu. It also makes Open, Settings, Close
Window, and the native Edit actions first-class configurable commands rather
than menu-only exceptions.

### Focus tool toolbar

`F5` toggles keyboard focus between the focused tool's *content* and that
tool's own controls — the Git diff / GitHub toolbar, the Markdown preview
controls, the file-browser filter, and the Find-in-Files controls. It never
focuses Kosmo's own pane or window chrome. Which toolbar takes focus depends on
the focused tool, so `F5` is consistent across viewers: first press puts focus
in the toolbar, second press returns it to the content. On a Git diff or GitHub
reader the first enabled toolbar control is chosen, so a snapshot-only diff
(whose refresh button is disabled) still lands on an actionable control.

`F5` only claims the key when the focused tool actually has toolbar controls. A
focused terminal keeps `F5` for the running program, and a plain source tab
keeps it available for a user `F5` mapping in Moe. From a Markdown tab in either
preview or source mode, `F5` toggles the preview controls. The action works in
detached windows too and is reachable from the Window menu. Because the menu
would otherwise perform the action unconditionally, the menu item deliberately
carries no key equivalent; `F5` dispatches only through the window's binding
table, which declines when no toolbar applies. On macOS the F-key row doubles
as media keys, so `F5` may require the `fn` modifier or the
standard-function-keys preference; macOS therefore also binds
`Command-Control-T` to the action by default, which needs neither.
`keybindings.json` can rebind or remove either spelling (see below).

### Branch actions in Files

Open the branch selector and hold Option on macOS or Alt elsewhere. Each
local branch shows a submenu with actions to switch, compare with the current
branch, copy its name, or fast-forward it from the matching branch on origin.
The Update submenu is always available. It can fetch from origin or pull the
current branch with a fast-forward only.

Choose **Clean Up Branch** to remove one verified merged branch, or
**Update → Clean Up All** to review a checklist of merged local branches.
Kosmo checks the default branch's history and contents, which can also
verify a squash merge. **Delete Branch** requires confirmation for a branch
whose merge could not be verified. The default branch and branches checked
out in worktrees are protected.

### Toggle Markdown source

`primary-Shift-M` (Command-Shift-M on macOS, Control-Shift-M elsewhere) switches
the selected Markdown tab between the pretty preview and the editable source,
mirroring the `</>` button. The chord is unused in the registry and by Moe's
default Vim mappings, so it does not collide with editor input. It acts on the
*selected* tab of the focused pane and leaves focus on the resulting content
view.

### Select with hints

The `F6` family selects text that is currently visible on screen, Kitty-style:
pressing the shortcut overlays short labeled markers on the matches, typing a
marker's label picks it, and the picked snippet is acted on. Labels are
prefix-free and assigned bottom-up, so the match nearest the cursor or prompt
usually needs a single keystroke. `Escape` cancels, `Backspace` edits the typed
prefix, `Enter` confirms a single remaining candidate, clicking a marker picks
it directly, and any other key — including scrolling or resizing — ends the
session and restores keyboard focus to the surface.

Every pane surface participates: Moe editors (skipping the gutter, tab line,
and status area), terminal tabs, Markdown previews and the Help reader, the
GitHub reader, and the Git diff's summary and expanded file sections. Markdown
code blocks inside previews are separate embedded views and stay unhinted for
now. Markers cover the visible portion only, and matching follows Kitty's
shapes: URLs with surrounding punctuation and brackets trimmed, existing file
locations (including `path:line`, `path(line, col)`, and `~` expansion resolved
against the terminal's or editor's working directory), selection-style words,
and lowercase hexadecimal hashes.

The actions pair a match shape with a follow-up: `F6` opens links in the
browser, `Shift-F6` opens file locations in the editor (at the hinted line and
column), `Alt-F6` and `Ctrl-F6` copy words and hashes to the clipboard, and
`Ctrl-Shift-F6` types a file location into the focused terminal. Like the
toolbar action above, `F6` claims the key only when the focused surface has
matches; a terminal program keeps the key when nothing matches, and the
bindings follow the same macOS fn-key reasoning with `Command-Control`
alternatives. Settings lists every action, and `keybindings.json` can rebind
them.

Both commands are ordinary registry actions, so Settings lists them and
`keybindings.json` can override them, disable them with `null`, or supply
alternatives as an array. For example one alternative next to F5 is
`"kosmo.focusToolbar": ["f5", "primary-shift-g"]`.

## Implementation notes

The implementation validates a resolved binding set before installing it:
duplicate bindings and prefix ambiguities are rejected, menus retain a route
to every action, and Settings always shows the final physical spelling. Tests
cover profile resolution, both JSON forms, policy routing, semantic edits, and
the scoped Vim pane namespace. Cross-platform validation should continue to
cover Insert-mode `Ctrl-W`, `Ctrl-F4`, and desktops that reserve a system-key
binding.

Avoid using Hyper as a default: many keyboards do not have it. Avoid making Alt
or Control-Alt the primary GUI namespace as well; they collide with menu,
window-manager, and international keyboard behavior. Super remains deliberate
and optional through the `macos` profile outside macOS, where users can choose
it for a compatible window manager. Configurable profiles, Settings visibility,
and menus are more reliable escape hatches than a new mandatory modifier.
