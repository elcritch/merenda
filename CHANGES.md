# Changes

## 0.42.0

- Avoid redrawing the same macOS Dock icon as each window opens.
- Reuse search button icons so reopening search bars doesn't queue duplicate
  images in idle windows.
- Reduce memory use when redrawing terminals by combining adjacent cells with
  the same background into one rectangle per span.
- Stop retaining an empty resource manifest per redraw in the threaded renderer.
- Keep Markdown disclosure buttons aligned with their headings during layout.
- Require FigDraw 0.56.2 to release Metal drawables after window resizes,
  clean up Cocoa surfaces on close and reduce render-target memory.
- Release windows and their view trees after a native window close.
- Break ownership cycles in window controllers, collections, tab bars, file
  browsers, dialogs, color pickers, view inspectors and Tekton editor windows.
- Let text storage and resource documents release their undo histories. Replaying
  a snapshot after its owner has gone away consumes the entry without editing.
- Release scheduled animations and hidden-window references when their windows
  close.
- Replace `setPopupDoneHandler` with `PopupWindowDelegateProtocol` and a weak
  `popupDelegate` assignment.
- Use weak delegates and protocol events for native window input, popup
  behavior, settings controls, search bars, and calendar and time pickers.
- On Linux and the BSDs, the main menu goes to the desktop's global menu (the
  KDE, Xfce and MATE appmenu panels, and Wayland panels with an AppMenu
  registrar). The menu is served as `com.canonical.dbusmenu`, so items and
  shortcuts work from the panel, and the window's menu bar hides while a
  registrar holds the menu. Set `MERENDA_GLOBAL_MENU=0` to keep it in the
  window. libdbus-1 is loaded at run time.
- Add `DropZone`, a place to drop files: a dashed outline around an icon, a
  title and a hint, which takes the accent colour while files are over it.
  Drops call `onDrop` with the file paths and clicks send its action. Apps
  that receive drops another way can set `targeted` and call `receiveFiles`.
  Themes style it with the `drop-zone` role.
- Add `HeaderBar`, a title bar that apps draw themselves, with a title,
  subtitle, views at either end and window buttons in the desktop's layout.
  Dragging it moves the window and a double click maximizes it. Themes style
  it with the `header-bar` role.
- Windows created without `wsmTitled` have no system title bar or border.
  Resizable ones keep a 6 point resize edge. Add `Window.performWindowDrag` and
  `Window.performMinimize`; `zoom` maximizes the native window.
- Add `systemDecorationLayout` and `parseDecorationLayout` for the window
  button layout in GTK syntax, read from GNOME or Xfce settings on Linux and
  BSD, or from `MERENDA_DECORATION_LAYOUT`.

## 0.41.0

- Reduce retained drawing memory for rich text, tables and views with few
  drawing slots. Views allocate revision tracking on first use and slots
  allocate extra-layer handles only when needed.
- Require FigDraw 0.56.0 for compact retained glyph layouts and device-pixel
  snapping.
  Fractional glyph shift and glyph variant options have no effect.

## 0.40.9

- Plain-text tooltips can be up to 480 points wide and wrap long text,
  including Git branch names without spaces.
- Remove unused linker sections in FreeBSD and MinGW app builds.
- Use FigDraw 0.55.3 and lightweight SVG and grammar declarations in NimKit
  bindings to reduce client compilation.
- Require Matter 0.7.0 and Binny 0.16.0.
- Source builds of the NimKit shared library use Chronos HTTPS by default.

## 0.40.8

- Windows menu bar menus open below their labels inside the app window.
  Menus use the available height and keep shortcut labels clear of scrollbars.
- Keep window sizes and size limits in logical units in DPI-aware Windows apps.
- Require FigDraw 0.55.2 for Windows DPI and popup placement.

## 0.40.7

- On macOS, the dedicated renderer can scroll buffered Markdown and HTML
  content as soon as the view accepts a wheel event. It waits for the next
  scene when the destination needs new content.
- Background text layout now indexes document elements by position so
  scrolling can find nearby images, tables and code blocks without scanning
  the entire document.
- Code blocks reuse the document's syntax colors until they first need
  their own horizontal scroller.
- Scrolling with a large selection reuses its highlight rectangles until
  the text layout changes.
- Selection highlights follow the visible text in Markdown and HTML table
  cells, including wrapped and right-aligned text.
- Fix a hang when quitting Fixpoint after an HTML view started the first
  download. Shared-library clients and NimKit now use the same URL loader
  implementation and message queue.
- NimKit reuses buffered lines while scrolling Markdown, HTML and long text
  documents. Nested views calculate their visible area in one pass through
  the clipping ancestors. Tall windows draw up to 360 extra points above
  and below the viewport while embedded views still load a screen ahead.
- Fixpoint avoids a full-window clipping pass for each upvote button in
  the story list. NimKit also uses lighter masks for rectangular leaf
  views, tab faces and collection backgrounds.
- Markdown and HTML views submit the scroll position before preparing nearby
  embedded views in half-screen steps. Large jumps load the destination
  immediately.
- App builds omit [debug symbols](docs/install-apps.md#debug-symbols) by default.
  Pass `-d:debugSymbols` for compact backtraces or add `-d:fullDebugSymbols`
  for detailed local variables and types.
- MinGW backtraces under Wine resolve source locations from the Windows executable.
- The font settings no longer block the main thread by rebuilding the picker
  for every font family while the list loads.

## 0.40.6

- NimKit opens menus with submenus inside the app window by default so the
  parent popup does not clip the submenu.
- NimKit tables keep the first row visible when a theme changes the header height.
- NimKit segmented controls keep the selected option visible when focus moves away.
- Update to Sigils 0.45.0 and use Thetos `Box` for background text layout sources.
- Defects in the NimKit shared library terminate the host process. Its Nim
  bindings continue to forward catchable exceptions to the caller.
- Update FigDraw and Siwin so Windows programs load Vulkan when a Vulkan window
  is created.
- The NimKit shared library now exposes the default table input handlers,
  row and scrollbar geometry, chips, file browsers, user defaults and built-in
  theme constructors.
- Added [NimKit plots](docs/plots.md) for line and area charts, grids and rings.
- Added Loadline-Nk under `apps/loadline`, a native NimKit system monitor with
  live resource charts, a searchable process table and terminal and metrics modes.

## 0.40.5

- `nim test` and `nim integration` use Atlas to report failed unittest checks.
- The NimKit shared library exposes terminal session I/O and state, native
  window access and close operations, and `hasImage` and `clearImageCache` for
  its render cache.
- Tekton now lives under `apps/tekton` and builds against the NimKit shared
  library. Its CI tests run on Linux.

## 0.40.4

- The Windows NimKit library starts on PCs without Vulkan and uses OpenGL there.
  It is built with Nim's C backend, because the incremental one made
  `vulkan-1.dll` a startup requirement.
- Cached CI builds of the NimKit library only rebuild what changed since the
  cached build.
- Windows CI and release builds use a faster build of the Nim compiler under
  Wine.
- NimKit builds that GitHub drops for lack of a macOS runner are rerun
  automatically. Pull requests skip the macOS builds from the third attempt.

## 0.40.3

- Windows CI builds its test programs and examples on Linux under Wine, then
  runs the test programs on Windows.
- CI jobs share one dependency cache and keep separate compiler caches,
  including one for the incremental NimKit library build. Only main saves them,
  and pull requests start from its latest build.
- NimKit releases no longer wait for a separate macOS 26 load check.

## 0.40.2

- Update Sigils to 0.44.1 to share protocol descriptors across NimKit factories.
- Inline menus and submenus adjust their placement at window edges; submenus
  open to the left when there is no room on the right.
- Inline menus remain selectable when they extend beyond clipped containers.
- Double-click selects a word and triple-click selects a paragraph in text
  editors and terminals, including across wrapped lines.
- Terminal links and compiler diagnostics remain clickable across soft wraps.
- On macOS, Control-A and Control-E move to the beginning and end of the
  logical line in multiline text, including across wrapped lines.
- Chronos-backed builds use the system LibreSSL for TLS on macOS, OpenSSL 3 on
  other Unix systems, and BearSSL on Windows. macOS builds no longer need
  OpenSSL; other Unix builds require its headers and libraries. Pass
  `-d:chronosBearSSL` to use BearSSL on any platform.
- `nim buildDynlib` uses Nim's incremental compiler by default on Nim 2.4.4
  and later. Pass `-d:merenda.nimkitBackend=c` to use the normal C backend.
- In Fixpoint, the right arrow opens the selected story, and unread stories
  display a dot in the list.
- Fixpoint adds responsive side margins to articles and comments on wide readers.

## 0.40.1

- Require Nim 2.4.4 or newer, as required by Binny 0.15.0.
- Downstream projects can request the `dynlib` Atlas feature to download a
  matching NimKit library or build it locally when unavailable. See
  `docs/nimkit-dynlib.md`.
- `nim -d:merenda.nimkitBackend=ic buildDynlib` builds the NimKit shared
  library with `nim ic`. Rebuilds skip unchanged modules, including the
  standard library, and reuse the generated export root. On FreeBSD a
  rebuild without changes takes about 55 seconds instead of 200. Requires
  Nim 2.4.4 and Binny 0.15.0 or later.
- NimKit release builds use Nim 2.4.4's incremental backend. The library builder
  stores its caches under `deps/.nimcache/`.

## 0.40.0

- Add Windows 11 and GTK4 themes, each with a dark variant, and the `fluent` and
  `adwaita` chromes that draw their marks and edges.
- Themes can inset row highlights, mark selected rows with a bar, and set the
  height of popup rows. An explicit `itemHeight` still wins.
- Chromes can draw checkmarks, radio bullets and drop-down chevrons through
  `drawChromeMarkFor`. Open popups carry the `popup-list` style class.
- Add `CollapsibleSection`, a titled container whose content folds away under a
  header with an animated arrow. Themes choose between a plain and a card layout.
- `addSvgMtsdf` can turn a tinted icon with `rotation`. `disclosureTriangleIcon()`
  and `disclosureChevronIcon()` join the built-in icons.
- `MERENDA_BACKGROUND=1` keeps windows from taking keyboard focus on macOS,
  Windows and X11 window managers that honor it. On macOS they are also invisible.
  The test runners use it by default.

## 0.39.1

- Update Reni to 0.5.0 or later.

## 0.39.0

- Git services, workspace discovery, and project file search moved to Kosmo.
  Imports now use `kosmo/services/git` or `kosmo/services/filesystem`.
- Multiline text editors keep the caret in view while typing.
- Fixpoint uses bracketed arrow links for comment votes.
- Clicks on article links and images in Fixpoint use their rendered bounds.
- Removed the Glyph Positioning dropdown from Merenda Settings.

## 0.38.9

- Prebuilt NimKit libraries support subclasses and checked casts in consumers
  whose Sigils sources live in a different checkout. The release smoke test
  builds a consumer against relocated copies of the dependencies.
- Background workers and apps use Thetos `SharedPtr`, matching Sigils 0.43.

## 0.38.8

- NimKit release archives for macOS and Windows are now `.zip` files. Linux and
  FreeBSD stay `.tar.gz`.
- Each NimKit release archive has a matching `nimkit-<platform>-<arch>-symbols`
  file with the library's debug information. The library keeps its symbol table
  for backtraces and links to the separate debug file (a dSYM on macOS). Build
  with `nim -d:merenda.nimkitDebugInfo buildDynlib` to include debug information
  in a local library.

## 0.38.7

- The editor, agent sessions, SSH helper, installers, and app releases moved to
  [Kosmo](https://github.com/elcritch/kosmo). Use `kosmo/services/agentsessions`
  and `kosmo/services/remote/projects` for those APIs. For standalone NimKit
  applications, enable `terminal` and `mermaid` in place of the old `kosmo` feature.
- Releases attach prebuilt `libmerenda_nimkit` archives for Linux (amd64, arm64),
  macOS (arm64, amd64), Windows (amd64) and FreeBSD (amd64). Each archive pairs
  the library with the Nim bindings generated from the same build.

## 0.38.6

- Kosmo can run Claude Code and Codex [over SSH](https://github.com/elcritch/kosmo/blob/main/docs/agent-sessions.md#chats-over-ssh)
  on macOS and Linux. Remote chats use the host's profiles and can reconnect
  to active turns and approvals. Direct mode is available when the host
  cannot keep a persistent helper running. The agent menu lists SSH aliases
  and recent remote projects without polling hosts.
- Run `install_remote.sh` on macOS, Linux or FreeBSD to install
  `kosmo-remote` from the matching release archive.
- Windows releases now ship a single amd64 app archive and its debug symbols.

- Drag queued messages in Kosmo to change their send order. Select a row
  and click **Edit** to change its text or settings in the composer.
- Kosmo runs several chats at once, each with its own client. A Codex chat
  can start while a Claude Code turn runs.
- Codex subagents and background commands keep running after the turn that
  started them ends. Kosmo used to end the client and interrupt them. The
  composer shows what still runs, and a follow-up reuses the same client.
- Right-click a chat in Kosmo's history to open it, continue it in a
  terminal, stop its turn or background work, copy its ID, resume command or
  transcript path, or show its transcript in Finder.
- Choose Claude Code or Codex and a profile in the toolbar, then click
  **New** to start a chat. Both agents are available regardless of the
  history filter. Rings beside Send show the displayed account's remaining
  five-hour and weekly limits.
  [Agent sessions](https://github.com/elcritch/kosmo/blob/main/docs/agent-sessions.md#accounts)
- NimKit progress indicators gain a ring style, `pisRing`, and a
  `progressColor` tint.
- Markdown and HTML readers wrap text inside measured table cells and draw
  continuous column dividers and header rules.
- Kosmo keeps chat settings above the progress and send controls at every
  pane width. Codex chats offer Standard and Priority processing.
- Kosmo uses ACPort for live chats when a Codex or Claude ACP adapter is
  installed. Local transcripts and Git snapshots still power history and diffs.
- Links in Kosmo chats open local files in the editor and web pages in the
  default browser.
- Fixpoint marks the paragraph or comment chosen with the keyboard with a
  bar in the margin instead of highlighting its text. In the comments, right
  selects a comment and left lets it go.
- Signed-in Fixpoint readers can reply to a comment in a box that opens under
  it in the thread, from the comment's "reply" link or `r`. ⌘↩ posts the reply
  and Esc closes the box, keeping the draft. Readers also see their karma
  beside the logout button, and the comment vote arrows sit farther apart.
- `TextView.selectionDisplay` can show a selection as a bar in the left
  margin instead of a highlight.

## 0.38.4

- On macOS, closing a NimKit application releases its windows. The native
  main menu no longer keeps the application alive.
- Arrow keys move the caret in the search field of Kosmo's Markdown preview
  again instead of scrolling the document behind it.
- Kosmo's chat view lists the same models as each client's command line
  interface, including versions and older models, and adds a Permissions
  menu: Claude Code permission modes or the Codex sandbox. Opening a chat
  selects the model and effort of its latest turn.
- Claude Code and Codex approval requests appear in the chat with Allow,
  Allow for this session, and Deny links. [Agent sessions](https://github.com/elcritch/kosmo/blob/main/docs/agent-sessions.md)
- Stop interrupts Claude Code over its chat connection. The next prompt
  can reuse that process, and withdrawn Claude approvals disappear from the chat.
- Return sends a chat message and Shift+Return queues it while a turn runs.
  Ctrl+Return and Option+Return insert a line break.
- While a turn runs, the chat view shows the activity, elapsed time, and
  generated tokens. **New chat** works while another chat's turn runs.
- Each project root has its own Agent Sessions tab, chosen from the active
  file or from the root's context menu. A continued chat runs in the
  directory it started in. **Continue in Terminal** resumes the displayed
  chat in the client's terminal interface.
- Claude Code chats started in Kosmo appear in `claude --resume`'s session
  picker after their first turn.
- Kosmo's chat view shows its working spinner while a Claude Code turn runs in
  another client, such as a terminal, even without Kosmo's hooks installed.
- Chat history rows mark each chat's provider with a small colored symbol
  instead of its name: an asterisk for Claude Code and a prompt for Codex.
  Hover over the symbol for the name; **Search chats** still matches it.
- NimKit gives each top-level window its own render thread on supported
  backends. A covered Metal window can wait for a drawable while other
  windows keep updating. Popups and sheets use their owner's thread.
  `isThreaded` and `rendererThreadId` now take a `Window`.
  [Input latency measurements](https://github.com/elcritch/kosmo/blob/main/docs/input-latency.md#keeping-other-windows-responsive)
- New windows get a delayed follow-up redraw so panels such as Kosmo's
  About window can recover when the compositor drops their first frame.

## 0.38.2

- On macOS and iOS, NimKit's renderer thread runs at user-interactive priority.
  This reduces missed frames during scrolling and shortens hover latency under
  CPU contention. [Kosmo input latency measurements](https://github.com/elcritch/kosmo/blob/main/docs/input-latency.md)
- Pin FigDraw to 0.54.1 for Metal texture upload and screenshot
  readback fixes on Intel Macs and support for caller-supplied drawables.

## 0.38.1

- Idle text editors stop requesting redraws after layout settles. Kosmo's
  chat and indexing spinners share a 12 Hz clock with cursor blinks. Text
  cursors toggle every 11 steps by default and terminal cursors every 6.
  Short transitions keep their usual frame rate.
- Kosmo's Files and Find sidebar slides open and closed like chat history.
  Click again mid-slide to reverse direction.
- Chat history closes again when the pane shrinks below 740 points. The
  composer shows its full focus ring, and DarkBSD uses the Stop button's
  text color for its spinner so the dots stand out against the red background.

## 0.38.0

- Kosmo opens [individual images](https://github.com/elcritch/kosmo/blob/main/docs/kosmo-workspace.md#image-tabs) in
  read-only tabs with zoom, fit, scroll, and reload controls. Click a local
  image in a Markdown preview to open it at full resolution.
- Kosmo’s [Agent Sessions](https://github.com/elcritch/kosmo/blob/main/docs/agent-sessions.md) tab (`primary-Shift-K`)
  lets you start or resume Claude Code and Codex chats, steer live tasks
  (`primary-Return`), queue editable follow-ups (`primary-Shift-Return`),
  and stop live replies. Spinners mark active chats in the list. Search local
  history, expand commands as they run, and review changes by turn, including
  shell edits observed in a Git workspace. Transcripts follow
  Kosmo’s interface theme and highlight shell commands, JSON tool arguments,
  and code snippets in prompts and replies. The scrollbar keeps a fixed gutter. Add
  `kosmo --codex-hook` for live Codex activity. Existing Claude hooks and
  shortcut overrides continue to work.
- Kosmo [sticky notes](https://github.com/elcritch/kosmo/blob/main/docs/kosmo-workspace.md#sticky-notes) support undo,
  redo, bold, italic, underline, and strikethrough. Formatting survives
  reopening a project. Type `>new sticky` in Quick Open to create a note.
- NimKit’s `TextView.setTextTint(range, tint)` temporarily multiplies the
  foreground colors in one rune range without changing text storage or layout.
  Use `color(1, 1, 1, 0.5)` to halve the opacity and `clearTextTint()` to
  reveal the current colors, including syntax highlighting that arrived later.

## 0.37.2

- After the last Kosmo window closes, menu commands remain available until
  the application is released. Idle sessions no longer keep the application
  and its closed windows alive.
- Kosmo releases file handlers when Quick Open is dismissed and custom callbacks
  when Git diff and GitHub tabs close. Saved menu items and buttons can safely
  outlive the views that handle their actions.
- The release builds of Kosmo, Fixpoint and Yoggy now use the same NimKit
  shared library. Keep it beside the executables on Linux, FreeBSD and Windows.
  Each Mac app includes its own copy. Linux amd64 now has one release archive.
- Build the Windows releases on Ubuntu under Wine and verify the resulting
  archives on Windows.
- NimKit compiles faster by keeping Pixie's paint converter and KiwiBerry's
  numeric converters out of unrelated modules. If your code relied on these
  implicit conversions through NimKit, import `pixie` or `kiwiberry` directly.
- Compiling Kosmo against the NimKit shared library skips FigDraw's OpenGL
  and Vulkan renderers. Rebuild the library and bindings with `nim buildDynlib`
  to pick up the narrower imports in the generated bindings.
- FreeBSD can build and load the NimKit shared library with terminal support
  enabled, including when building Kosmo.

## 0.37.1

- `nim install_apps` now builds the selected apps before installing them.
  Use `--skip-build` to install an existing build.
- Git branch menus and other popup lists use the active theme for disabled
  actions, separators and scrollbars.
- Local Kosmo builds reuse the NimKit shared library and bindings on Nim
  newer than 2.4.2. The macOS app includes its own signed copy of the library.
- Kosmo releases now include native Mac apps for both Intel and Apple silicon.
  The installer selects the matching archive automatically.
- Release archives now include Fixpoint, Yoggy and the matching NimKit shared
  library. The static Linux musl archive remains Kosmo-only.

## 0.37.0

- **Breaking change** — NimKit now requires explicit conversion to `ObjectValue`.
  Use `let value = toObj(42)` and `tableCell("score", toObj(31))`. Existing
  `toObj` calls work as before. This keeps 18 implicit conversions out of
  overload resolution when compiling code that imports NimKit.
- Yoggy installs Nim's tutorials and tools guide from nim-lang.org with the
  DevDocs set and lists them under Tutorials, so the overview's tutorial links
  open in Yoggy. A set installed earlier downloads them the first time one of
  those links is followed. Each API entry ends with an Online link to the same
  entry on nim-lang.org.
- Yoggy shows DevDocs pages as native HTML instead of converting them to
  Markdown, so each entry's description sits indented under its signature, as
  on nim-lang.org.
- Markdown and HTML documents leave more room above and below code blocks.
- Code block panels line up with the text around them, with the code
  indented inside the panel, instead of starting left of the text.
- Markdown and HTML tables whose cells fit on one line render in the body
  font, with columns placed by tab stops at measured positions. Other tables
  keep the monospaced grid, which wraps cells and scrolls wide tables.
- Text layout honors paragraph tab stops and default tab intervals.
- HTML tables read more like the page: text in buttons, such as sortable
  headers and row names, is kept; icons, decorative images and content hidden
  from screen readers are dropped; blocks in a cell are separated by a space;
  and text with a `line-through` class is struck through.
- Markdown and HTML code blocks, including Kosmo's Git diffs, now use a subtly
  shaded background instead of a border. Every reader theme, light or dark,
  gets a shade with the same small contrast against its paper. Set
  `codeBlockStyle.outlineWidth` to draw a border again.
- A fenced code block's language now appears as a small, faint tag in the
  block's top-right corner instead of a `[language]` line above the code, so
  copying the block no longer includes it.
- Kosmo's Git diff shows each file as one shaded card that holds its name row
  and its diff. Added and removed line tints run to the card's edges, and a
  collapsed file is a single shaded row.
- Kosmo's Git and file confirmations, sheets, and other dialogs now follow
  the theme and fonts of the window that opened them, including overrides
  set in Kosmo Settings.
- In Kosmo Settings → Appearance, turn on “Switch text themes with appearance”
  to apply matching colors to the editor, terminal, Markdown, Git diffs and
  GitHub. Choose Customize to save or restore defaults for each appearance.
- Kosmo's GitHub view opens a separate tab for each project root. Showing
  GitHub for another root no longer replaces the open project's issues and
  PRs, and showing a root again selects its existing tab.
- NimKit adds the Seafoam and Seafoam Dark themes: cool slate surfaces, rounded
  fields and glossy buttons, with a mint accent for default buttons, checkboxes
  and selection. Choose them in Merenda Settings, set `NIMKIT_THEME=seafoam` or
  `seafoam-dark`, or call `initSeafoamTheme()` or `initSeafoamDarkTheme()`.
- Text views that paint a content theme's background, such as Markdown and HTML
  readers, keep the Merenda theme's selection hue but adjust its lightness and
  opacity for that background. Selections stay readable on light and dark
  reading themes. An explicit `selectionColor` still takes precedence.
- Fixpoint highlights the selected story with the theme's selection color
  instead of a fixed orange, and story cards follow theme changes made in
  Merenda Settings.
- NimKit removes the Nebula theme. Saved settings and `NIMKIT_THEME` values
  that name `nebula` now fall back to the default DarkBSD theme.
- Kosmo uses NimKit's area imports for search, layout, and main-thread work.
  Custom containers can import `setFrameFromLayout` from
  `merenda/nimkit/viewgeometry` in both static and shared-library builds.
  Kosmo can also build against the shared library when the Kosmo feature is
  enabled in Atlas.
- In Kosmo's Quick Open, type `>` to browse editor commands and their shortcuts.
  Type part of a name, then press Enter or click a command to run it.
- Kosmo's Quick Open sorts paths alphabetically, ignoring case. Stronger fuzzy
  matches still come first. Project updates keep the list scrolled to the same
  file, even when the highlighted file is off screen.
- Fixpoint opens a story when you press Enter on it or click it. Moving the
  selection with the arrow keys no longer loads each article. In the article or
  comments, Enter selects the paragraph, heading or comment nearest the top.
  Up and down then move between them, with comments in thread order. Enter
  folds the selected section or comment, and Escape clears the selection.
- Yoggy has a light/dark button beside its theme menu. It switches a theme to
  its `-light` or `-dark` counterpart, or to GitHub's theme when there is none.
- Run single-window NimKit apps on [iPhone and iPad](docs/ios.md) with UIKit
  and Metal. Content follows safe areas, the software keyboard and Dynamic
  Type. Application delegates and notifications now distinguish entering
  the background from temporarily losing activation.
- NimKit uses Siwin's frame API for threaded rendering and live resize.
  Replacing a queued frame cancels it. UIKit, OpenGL and software rendering
  continue to draw directly on the window thread. A live-resize frame drawn
  there also finishes through its Siwin frame, so Siwin presents it with the
  new window size. `submitRenders` and `submitRenderScene` no longer take
  `synchronousPresent`, and `HostWindow.synchronousPresent` is now
  `renderingResize`.
- On macOS, the OpenGL fallback can draw its first frame as soon as the
  window opens, even before AppKit delivers the first event.
- The NimKit shared library exports NimKit's sun and moon icons, so Fixpoint and
  Yoggy draw them inside the library that renders them.
- Fixpoint and other HTML views keep table columns aligned when cells include
  small print. Table text uses one size, with small print shown in a muted color.
- `nim build_apps` and `nim install_apps` accept lists of Fixpoint, Yoggy, and
  Kosmo. The build task writes to fixed app folders under `build/`. Fixpoint
  and Yoggy use one build of the NimKit shared library and bindings.
- Kosmo release builds use HarfNim 0.3.6 or newer for shaping and bidirectional
  text on all platforms, including the static Linux build.
- Merenda Settings offers Off, Light, and Full font hinting with HarfNim.
  Hinting defaults to Off on macOS and Light elsewhere. Changes apply to open
  windows, and Kosmo can save the selection.
- Resizing a window on macOS no longer exposes white or stale edges. Each
  resize step shows the window's new size together with the frame rendered
  for it, as in Cocoa and Qt apps. When frames are slow, the resize slows down
  instead of showing mismatched content.
- X11 resize steps on Linux and BSD wait for the render thread before
  acknowledging the window manager. Compositors that support extended X11
  resize synchronization keep showing the previous frame until the resize
  is acknowledged. Vulkan uses a presentation wait on drivers that support it.
- Wayland schedules one render for the latest resize after acknowledging the
  configure. This lets the render thread draw the new size before the next
  buffer commit.

## 0.36.3

- Merenda uses HarfNim 0.3.0 or newer by default with automatic font fallback.
  Pass `-d:figdrawTextBackend=runtime` to use HarfBuzz and FriBidi with Pixie fallback.
- The Hacker News reader is now Fixpoint. It also handles text-only pages
  served as HTML.
- The Yoggy documentation browser now builds from `apps/yoggy/yoggy.nim`.
- `nim install_fixpoint`, `nim install_yoggy`, and `nim install_kosmo` install
  the apps with desktop icons on macOS, Linux, FreeBSD, and Windows.
- Changing UI scale redraws text and keeps Wayland window geometry
  in sync with the rendered area. The Fonts browser fits new columns within
  its current width.

## 0.36.2

- The Hacker News reader extracts readable articles on the shared worker pool
  and shows a spinner while the selected article loads.
- With the Atlas `mermaid` feature, the Hacker News reader renders Mermaid
  diagrams using the same viewer as Kosmo. Both use the upstream Nimaid SVG
  renderer.
- The Hacker News reader lays out article text before loading nearby images
  and diagrams. Comments load when opened, and cached redirects retain the
  destination URL for relative links and images.
- HTML and Markdown viewers lay out new documents on a worker and can show
  the initial viewport while the rest of the document lays out. The Hacker
  News reader dismisses its spinner once the first viewport is ready.
- The Hacker News reader updates the loading indicator on the affected story
  card without remeasuring the story list.
- Back and Next browse Hacker News story pages. A- and A+ change article and
  comment text size.
- The Hacker News reader places paging and refresh below the story list. The
  reader toolbar offers bundled text themes, a light/dark switch, and text size.
- Ctrl-scroll moves three times as far in Hacker News articles.
- Hacker News comment bylines use smaller, muted text that follows the reader theme.
- Markdown and HTML viewers shade alternating table rows.
- HarfNim builds use system font fallback for glyphs missing from the selected
  font.
- NimKit adds `CompactButtonStyleClass` for low-emphasis row actions. The Hacker
  News reader uses it for story votes.
- Kosmo's Markdown preview buttons use the theme's standard padding. The font
  size buttons read `A−` and `A+`, as in Yoggy.
- In Kosmo Git Diff, choose **Parent commit** from either history menu to select
  the commit the branch forked from: the parent of its oldest first-parent commit
  outside the repository's default branch. The default branch has no parent
  commit.
- The Hacker News reader can log in and vote. Arrows beside stories and
  comments, or `u` for the selected story, upvote, downvote where Hacker News
  allows it, and take votes back. Only the session cookie is saved, in a file
  only the user can read. `o` and `c` open the selected story's article and
  its Hacker News page in the browser, and each article starts with a link
  to the original page. Each comment's `[–]` folds it and its replies to one
  line, and `[+N]` unfolds it. Opened stories are remembered between
  launches; their titles dim and they are marked "read".
- Add `SecureTextField` for passwords. It shows a bullet per character, edits
  in place instead of in the window's shared field editor, cannot copy or
  cut, and reports only bullets to accessibility. Text fields that edit in
  place can paste plain text.
- Alerts grow to fit a tall accessory view, such as a form, so their buttons
  stay inside the window.
- Bold code and bold table cells stay monospaced on macOS, whose monospaced
  system font has no separate bold file, so table columns line up.
  Superscript and subscript digits, such as footnote references, use Unicode
  script characters; other superscripts are set smaller.
- The Hacker News reader uses BearSSL for HTTPS in Chronos builds. Release
  builds use Sigils 0.41.1, and Windows release jobs install Nim through Atlas.

## 0.36.0 and earlier

- Merenda Settings' Appearance tab adds a Text Rendering option (#290). It
  chooses glyph positioning (Automatic, Standard, Subpixel shift or Subpixel
  glyphs) and can soften edges with an LCD filter. Changes apply live to every
  window, including windows drawn on the render thread, and Kosmo saves them
  in `merendaGlyphPositioning` and `merendaLcdFiltering`. The options apply
  to the OpenGL and Vulkan renderers. Automatic uses subpixel glyphs below
  1.5x scale, where they are sharpest, and standard positioning above it.
  Setting `FIGDRAW_TEXT_SUBPIXEL_POSITIONING` overrides Automatic.
- Text in boxes at fractional positions, such as right-aligned labels, stays
  sharp on every renderer. FigDraw 0.52.2 snaps glyphs to device pixels with
  both standard and subpixel positioning, including on Metal and the
  software renderer.
- Popups open as native popup windows on GNOME/Mutter Wayland instead of
  falling back to inline presentation. FigDraw 0.52.1 brings siwin's support
  for parenting popups to libdecor-decorated windows.
- Each new window logs a "Merenda window display" line with its window system,
  XWayland status, renderer, native and applied scale, resolution, screen and
  framebuffer size, and text rendering, to help diagnose blurry text.
- Add `tools/merenda_mcp.nim`, an MCP stdio server over development control,
  so agents such as Claude Code can list an app's windows, take screenshots as
  images, send pointer, key and text input, and load CSS themes. Each tool
  takes `pid` or `socket`, or uses the server's `--pid`/`--socket` default;
  `merenda_apps` lists the default per-user sockets. The adapter lives in
  `merenda/nimkit/devcontrol/mcp`. See [docs/dev-control.md](docs/dev-control.md).
- Development control gains `accessibility` and `accessibility-action`
  commands, in `merenda-dev` and as the `merenda_accessibility` and
  `merenda_accessibility_action` MCP tools. They list a window's accessibility
  elements with roles, labels, values, traits, actions and frames in pointer
  coordinates, and perform an element's action, such as pressing a button,
  by a stable element ID.
- Scrollers follow their document's size as it changes, such as text that
  lays out to a new height, instead of keeping their old knob until the next
  scroll. A scroll view retiles once in the next layout pass after its
  document resizes, and only its visible scrollers redraw.
- `HtmlView` shows HTML pages natively, sharing `MarkdownView`'s rendering:
  the page parses into a `DocTree` on the background worker, scripts and
  styles are dropped, and relative links and images resolve against
  `baseUrl`. `MarkdownParserConfig` gains `syntax` (`dsMarkdown` or `dsHtml`),
  `MarkdownView` gains `baseUrl`, and `resolvedAgainst` resolves a URL
  reference against a page address.
- A new `apps/` folder holds complete applications. The first,
  `apps/hnbrowser`, reads Hacker News in the layout of Figuro's HN browser:
  DirectView story cards in a `CollectionView`, with the selected article
  shown in a dark `HtmlView`.
- Labels can wrap: set `wraps` and the text wraps onto as many lines as the
  label's height holds, ending in an ellipsis when it runs out of room.
- Views can measure height-for-width through an optional `layoutSizeThatFits`
  hook, which `sizeThatFits` now consults. Wrapping labels and stack views
  implement it, and stack views lay out such children at the width they
  get, so a wrapping label in a stack takes the height its lines need.
- List collection layouts can size rows to their content: set
  `usesAutomaticItemHeights` and implement the delegate's
  `heightForCollectionItem`. DirectView `CollectionRows` implement it by
  measuring each row off screen.
- Views gain `cornerRadius`, which rounds their background and shadow.
- Collection views scroll by the standard 16 point line instead of the
  default layout's 64 point item height, which made them scroll several
  times faster than other views.
- The Hacker News app wraps long titles in cards that grow to fit, rounds
  the cards and shows each story's comment thread in a Comments tab.
- The Hacker News app extracts articles with a Nim port of Mozilla
  Readability and shows short pages without an article as they are.
  Embedded figures and players, which the reader cannot run, become links
  to their pages beside their captions. Comment replies are indented rather
  than set as quotes, so only the text a commenter quotes with `>` is greyed.
- `HtmlView` wraps `<pre>` blocks to the reader width and normalizes their
  spacing: tabs expand, edge blank lines, trailing spaces and the shared
  indentation are removed. `<dd>` definitions are indented.
- Markdown and HTML views set bold text and headings in a bold face of the
  macOS system font, which keeps every weight in one variable font file.
- `MarkdownStyle.definitionGuides` draws the quote bar beside `<dd>`
  definitions without the quote color, as threaded replies are shown.
- Themes choose how tabs meet their panel with `-nimkit-tab-mode` on
  `tab-panel`: `inset`, `traditional`, or the new `separate`, which keeps
  the tabs clear of the panel. `tabMode=` still overrides the theme. Punch
  uses traditional tabs; macOS tab segments have an opaque fill and border.
- Views maintain `:focus-within` on the ancestors of the first responder.
  Scroll views ring the visible keyboard focus of the view they scroll, and
  collection views ring their own.
- The Hacker News app steps between the story list, the article and the
  comments like Miller columns with the arrow keys or `h`, `j`, `k` and `l`,
  showing a focus ring, scrolls at Cocoa's line height, and keeps an even
  window margin.
- Table, outline, collection and cascading views in the macOS Dark and
  DarkBSD themes no longer show a bright ring: they had inherited Aqua's
  white inner highlight, which only suits light backgrounds.
- Markdown and URL asset downloads use Sigils 0.40.0's bounded async HTTP
  queues. The default uses Nim's stdlib and `-d:ssl` for HTTPS. The Atlas
  `chronos` feature selects Chronos, with `-d:merendaUrlAssetBackend=async` available
  to switch the HTTP queue back to the stdlib in a Chronos build.
- Combo boxes, popup menus and the color picker no longer crash on GNOME
  Wayland with "Wayland popup parent must expose an xdg_surface" (#289). When
  the platform cannot parent a native popup to a window, Merenda logs a warning
  and draws that window's popups inline, closing any partly created popup
  surface. A popup the compositor dismisses while it is being created also
  falls back inline instead of crashing. Native popups on GNOME need siwin's
  libdecor fix (levovix0/siwin#67).
- Hold Control while scrolling in Yoggy to scroll three times faster, as in
  Kosmo. Combo boxes and popup menus gain `controlScrollRows`, the rows a
  Control-wheel step moves their list; submenus use their menu's setting.
- `MarkdownView` parses with NimKit's own CommonMark and GitHub Markdown
  parser into a compact `DocTree` instead of using nim-markdown, which is no
  longer a dependency. The Nim manual parses in about 2 ms instead of 480 ms
  (nim-markdown also rendered HTML that the view discarded) and holds 0.5 MB
  instead of at least 2.3 MB. Output follows CommonMark where nim-markdown did
  not, for example soft breaks after images and emphasis next to punctuation. `MarkdownParserConfig` is now a plain value
  naming a `MarkdownDialect`; `initMarkdownParserConfig(dialect)` still builds
  one, and custom nim-markdown parsers are no longer supported.
  `markdownTextStorage` also accepts a parsed `DocTree`.
- Render updates no longer deep-copy text layouts and drawable paths before
  handing them to the renderer thread. FigDraw now shares these payloads
  through atomically refcounted, copy-on-write boxes, so Merenda's isolation
  pass is gone. Canvas drawables share their operations with the render tree
  instead of copying them on every redraw, and text line alignment only
  copies a shared layout when a line actually moves. Requires FigDraw 0.51.0
  and thetos 0.15.0 or later. Against FigDraw 0.50.2 with the text fixes
  below, a full redraw frame drops from 5.2 ms to 4.1 ms, Markdown load from
  91 ms to 84 ms, and typing into a large TextView from 26 ms to 23 ms.
- Text line metrics find each line's fonts once per span, by binary search,
  instead of scanning every span for every glyph, and resolve the text
  containers once per layout instead of once per line. Loops over shared
  glyph fields index them instead of copying the whole seq, which a `for`
  loop over a boxed FigDraw field would do. Markdown load and resize are
  roughly 2x faster together with the clipping change below.
- Clipped single-line text (text fields, labels, buttons, menus and table
  cells) shapes far less text per draw. `clippedText` measures only the
  prefix that could be visible and starts from the cut point the shaped
  glyphs predict, so it confirms the result with one or two measurements
  instead of bisecting with a full typeset per step. Text fields no longer
  lay out their whole string on every draw when not editing; the new
  `TextLayoutManager.containerBounds` gives the text rect without layout.
- Kosmo has floating sticky notes. **File > New Sticky Note** adds one over the
  workspace: translucent yellow paper over a blurred backdrop, with its top-left
  corner folded over. Drag the header to move a note, the bottom-right grip to
  resize it, and the × to delete it. Notes draw on their own FigDraw layer,
  above editors and below popups, and clicks in the folded-away corner reach
  whatever is underneath. Each project folder keeps its own notes, saved in
  `stickies/` beside Kosmo's `config.json` rather than in the project.
- Kosmo's **Show Claude Sessions** tab (`primary-Shift-K`) lists the prompts in
  a project's Claude Code sessions, newest first, with the files each prompt
  edited. Select an edit to see its diff in a separate Claude Diff tab, or
  combine a prompt's or the whole session's edits. Add `kosmo --claude-hook`
  as a Claude Code hook to refresh the tab immediately and show whether Claude
  is working or waiting for input. See [Claude Code sessions](https://github.com/elcritch/kosmo/blob/main/docs/claude-code.md).
- Nested NimKit submenus, such as Kosmo's **Check Out Remote Branch**, redraw
  when scrolled or hovered. Views drawn outside a parent that does not clip now
  trigger a window redraw at any depth.
- Set a default theme shared by Merenda apps in `merenda/config.json`.
  See [Merenda configuration](docs/configuration.md).
- Choose inline or native popup presentation at runtime in the global
  [Merenda configuration](docs/configuration.md#popup-presentation).
- New Kosmo windows and editor panes use the tab colors selected in Kosmo Settings.
- Kosmo keeps the branch checkout menu stable during Git updates and measures it
  once when opening.
- GitHub auto-refresh pauses between requests during ongoing workspace changes.
- Kosmo scrolls smoothly while agents or other tools edit files and run Git.
  Git status refreshes no longer rebuild the branch menu unless branches or
  worktrees change. NimKit only reinstalls the native macOS menu bar when a
  menu it presents changes, not when a popup or context menu does.
- Hidden NimKit views no longer trigger window redraws, so busy terminals in
  hidden containers stop costing frames.
- On macOS, Metal rendering no longer flushes the hidden OpenGL surface on the
  main thread every frame. FigDraw 0.50.2 includes the upstream Siwin change.
- NimKit reuses the font and image ID sets sent to the renderer on placement-only
  scene updates, reducing the cost of moving image-heavy views.
- Attach a tmux session with `kosmo --tmux work`, creating it if needed, or add
  `--ssh user@host` for a remote session. Each pane opens in a labeled terminal
  tab with scrollback in the originating or active Kosmo window. Closing the
  session's last tab detaches it from that window. Omit the session name to
  create a new tmux session locally or over SSH.
- Right-click a Kosmo tmux tab to open a tmux window or reopen a hidden pane
  in that session. Right-click a disconnected tmux tab to reconnect it.
- Use Terminex 0.4.3 to keep shell title updates out of command output.
- Release closed terminal tabs, Markdown previews, and editor panes in Kosmo.
  Closing a window also releases its file browser and table views.
- NimKit's `MonoTextView.rawEventAction` accepts a `nimcall` proc that receives
  the view and the input event. Existing `rawEventHandler` closures still work.
- Kosmo's Markdown, Git diff, and GitHub viewers implement NimKit's
  `TextSearchHostProtocol` to supply search text, reveal matches, and clear selections.
- Markdown previews draw fenced `mermaid` diagrams as SVG with native FigDraw
  text and support zooming and panning inside the preview. The Atlas `mermaid`
  feature is enabled automatically for Kosmo. Fences that cannot be rendered
  remain visible as code.
- Markdown previews use the zoomable SVG viewer for linked and embedded SVGs.
  Kosmo opens SVG and Mermaid files with its source and preview toolbar.
- Require Sigils 0.39.4 and Thetos 0.10.1 or later.
- Import NimKit by area, for example `merenda/nimkit/[controls, text, view]`.
  The full toolkit remains available from `merenda/nimkit`.
- New app: **Yoggy**, a native API documentation browser (`--features:yoggy`).
  It installs DevDocs sets (`yoggy --install nim`; Nim's stdlib downloads on
  first launch), fuzzy-searches their entries as you type, and renders pages
  with NimKit's Markdown view. Results tell overloads apart by their parameter
  types, `module.symbol` narrows a search, and opening an entry scrolls to it.
  Pages are converted from the small HTML subset documentation uses (about
  thirty tags), so no HTML engine is involved.
  A language menu switches between Nim and Nimony (built from the Markdown
  guides in nimony's `doc/` folder) and downloads a language on first use. The
  results show each entry's module in a second column. A toolbar above the page
  offers a searchable section list, reader themes and text size.
- Kosmo's quick-open fuzzy scorer moved to `services/fuzzymatch` as
  `fuzzyMatchScore`, with configurable word boundaries, so other pickers share it.
- The experimental NimKit shared library supports the button, checkbox, radio,
  counter, matrix, split-view, and text-field demos. Install dependencies with
  Atlas, then run `nim buildDynlib` using Nim 2.4.2 with `nifler`, `nifmake`,
  and the compiler sources. Compile clients with `nim c -d:merenda.nimkitDynlib`.
- Shared-library clients use the library's resource, theme, and widget
  implementations. Area imports such as `merenda/nimkit/[controls, view]`
  use the shared bindings with `-d:merenda.nimkitDynlib`, which also enables
  short imports such as `import nimkit/app`.
- Code that uses table setup helpers such as `installTableDrawingProtocols`
  can import `merenda/nimkit/tables/tableviews`. View layout internals such
  as `markLocalNeedsDisplay` are available from `merenda/nimkit/view/viewbase`.
- For direct imports, use `merenda/nimkit/view` for view bindings and
  `merenda/nimkit/debug/intrinsicprofiling` for intrinsic profiling. Import
  `merenda/nimkit/themes` for content palettes and `merenda/nimkit/text` or
  `merenda/nimkit/terminal` to apply them to widgets.

- Hold Option or Alt in Kosmo’s Files branch selector for branch actions.
  The Repository submenu fetches or pulls, and inactive local branches can be
  fast-forwarded from their matching branches on origin.
- Update → Fetch from Origin is now Repository → Fetch origin main:main (or
  master:master), which runs
  `git fetch origin main:main` for the default branch instead of fetching all
  of origin. It is disabled while that branch is checked out in a worktree.
- `kosmo --diff -c 'git diff main...'` shows the diff a shell command prints.
  The view's Refresh button re-runs the command, and Auto-refresh re-runs it
  every 2 seconds.
- Git Diff's revision selector tooltips show the full selected branch name
  and the checked-out branch.
- Repository → Check Out Remote Branch lists remote branches that have no
  local branch yet and switches to a new local branch that tracks the chosen
  one.
- Create and remove Git worktrees from Kosmo’s branch selector. Repository →
  New Worktree… creates a branch from the default branch, and a branch’s
  Check Out in New Worktree… uses an existing branch. Both place the worktree
  beside the main checkout by default and can open it in a new window.
  Branches checked out in another worktree appear in cyan, as in `git branch`,
  and offer Open Terminal Here. Linked worktrees also offer Remove Worktree…,
  which keeps the branch, refuses worktrees open in Kosmo, and can discard
  uncommitted changes.
- Clean up merged local branches, including squash merges whose changes
  are in the default branch. Repository → Clean Up All shows a selectable list
  before deleting branches.
- Import Git, subprocess, file listing, file search, workspace watch and
  inventory, and HTTP download APIs from `merenda/services`.
- Import URL values, atomic file writes, and back references from
  `merenda/foundation/[urls, atomicfiles, backrefs]`.
- Import shared workers, application-thread work scheduling, and timer dispatch
  from `merenda/foundation/[backgroundworkers, mainthreadwork, timerthreads]`.
- Import undo history and signal dispatch helpers from `merenda/foundation` and
  asset installation and URL loading from `merenda/services`.
- Import NimKit's shared UI types and selectors from `merenda/nimkit/core`.
- Merge open pull requests from Kosmo's GitHub view with a merge commit,
  squash merge, or rebase merge.
- Open the selected project's GitHub view with the shortcut when its root has
  focus in Files.
- Solve independent groups of constrained views separately, and skip the
  solver for views without constraints. In the DirectView task demo, 100-row
  live updates are 3–24 times faster. In the synthetic 300-row form and stack,
  the first layout is 8 times faster. Solved frames are unchanged.
- Reuse each view's solver variables across layout passes instead of
  allocating new ones for every solve.

- Keep frames that a container such as `StackView` assigns when the layout
  solver runs. The solver no longer resizes those views to their intrinsic
  size before the container stretches them back. Each layout pass now moves
  only views whose geometry changes, and geometry observers no longer cause
  repeated layout feedback.
- Add `performAfterLayout` to run work once the current layout pass finishes.
  Popup hosts use it to follow their anchor when layout moves it.
- Name the view whose frame changed in layout feedback diagnostics, rather than
  the root view.
- Redraw a control when its field editor starts or ends editing, so hosted
  table cells hide their previous value.

- Add a model-backed tag picker with shared input and chip views, configurable
  placement, and a reactive upload form example.
- Replace TokenField's `onSelect`, `onRemove`, and `onChange` callbacks with
  `tokenFieldDidSelect`, `tokenFieldDidRemove`, and `tokenFieldDidChange` Sigils
  signals. Connect a slot to the corresponding signal. Selection with
  `notify = false` skips the aggregate change signal and control action.
  The select signal and any query-clear signal still fire.

- Restore clipboard shortcuts in Kosmo Quick Open and show file paths in
  document tab tooltips.
- Add a match-case control to editor search and replacement.
- Limit Kosmo's Close Others tab action to the clicked tab's pane.
- Complete document tab closes by identity after a reload or deferred approval.
  Share relative tab selection between NimKit and Kosmo.
- Use collection operations on `DocumentTabs`, including `find`, `add`, `insert`,
  `delete`, `move`, and `clear`. Look up displayed tabs with `tabs[index]` or
  `tabs[id]`, select them with `selectedItem=`, and request a close with `closeTab`.
  Data sources supply models on reload.
- Use shorter collection APIs on `TabView`, `CompactTabView`, `Menu`,
  `ComboBoxOptionList`, `OutlineView`, and `CollectionView`. Set tab selection
  with `selectedIndex=` and use `trySelect` when the result matters. Menu
  lookups use displayed item indices: `menu{index}` and `menu{id}` return nil
  when absent, while `menu[index]` and `menu[id]` require an existing item.
- Rename NimKit's `acceptsFirstResponder` property to `focusable`, including in
  DirectView widget arguments and responder protocol overrides.
- Remove the experimental ViewSpec API. Use DirectView for declarative views.

- Show Kosmo's About information in a NimKit window that closes with Cmd-W.
- Open web links in Kosmo's Markdown previews in the system default browser.
- Scroll faster in Quick Open while holding Control.
- Keep window shortcuts working when the focused control is hidden or removed,
  including the Close Tab shortcut after switching tabs in Kosmo Settings.
- Add NimKit's `ToolbarFocusProtocol` so tools can toggle focus between their
  content and controls through the responder chain. Kosmo uses it for its
  readers, file browser, and file search.
- Replace `PopupListData` and `PopupListActions` with the `PopupListDataSource`
  and `PopupListDelegate` protocols. Pass their responder targets to
  `newPopupListView(dataSource = ..., delegate = ...)` and keep them alive while
  the popup uses them.
- Rename Kosmo's quick-open and file-browser types to `QuickOpenPanel`,
  `FileBrowserPanel`, and `FileTree`. Their constructors use the same shorter
  names.
- Use Sigils' keyed collections for NimKit bindings. The existing import path
  re-exports the Sigils API. Item projections yield `Opt[T]`, and keyed `get`
  raises `KeyError` for missing keys.
- Reflow Markdown tables after a cancellable resize timer. The application can
  wait for the timer while the viewport settles.
- Remove `findValidRequestorForSendType`. Search `responderChain()` with
  `findFirstReply` and the `validRequestorForSendType()` selector.
- Use FigDraw's SVG parser, resources, and renderer throughout NimKit.
  SVG resources expose FigDraw's `Vec2` size and support raster rendering through
  `renderMode = srmRaster`. SVG images use FigDraw's image cache.
- Use upstream Moe for Kosmo, with the merged POSIX Git process ownership fix.

- DirectView `onAction` and `onChange` handlers take the typed widget first,
  followed by the receiver and optional context. The receiver parameter can use
  a base type such as `Responder` or `DynamicAgent`.
- Pass an `ActionSelector` or a named sender-first proc directly to DirectView
  `onAction` and `onChange`, as shown in the form editor examples.
- Allow helpers to call `bindTextField` and `bindValue` on a mounted DirectView
  widget to use its existing scope. Bindings stop updating when the owning
  composition is released.
- Replace `arrangedSizing(policy)` with `this.arrangedSizing = policy` in the
  widget body.
- Use `this.patchText(value)` to preserve text drafts across body updates.
  `TextField(stringValue = value)` and `this.stringValue = value` can now
  overwrite a draft when the body reruns.
- Register DirectView bindings and actions through the widget with
  `this.bindTextField`, `this.bindValue`, `this.onAction`, and `this.onChange`.
  Add the widget receiver to existing calls in DirectView bodies.
- Bind a writable `Sigil[string]` directly with `bindTextField`. Use context-free
  callbacks when text or value bindings only need the controller.
- Fix DirectView bodies evaluating the host expression twice. A host can be
  cleared and rebuilt after a nested setter or key check raises.
- Preserve pending binding updates across callback failures and synchronize
  empty selection and selection mode in virtualized DirectView collections.
- Add `MerendaSettingsController`, which builds Merenda's Appearance,
  Typography, and Behavior settings pages for a host's own tab view.
  `MerendaSettingsWindow` is now a panel around the same controller. An
  optional inherited-appearance provider adds a "Use Merenda Settings" theme
  choice.
- Add Merenda's Appearance and Typography pages to Kosmo Settings. Their theme
  and fonts style only Kosmo windows, leave the application-wide Merenda
  appearance unchanged, and persist as `kosmoTheme`, `kosmoFont`,
  `kosmoMonoFont`, and `kosmoFontSize`. When these keys are empty, Kosmo
  windows follow Merenda Settings.
- Make Chronos opt-in for NimKit. Markdown image downloads use the shared
  Sigils worker pool by default. Enable the Atlas `chronos` feature to use
  Chronos for downloads and timers. Standalone projects can enable threaded
  terminal views with the `terminal` feature. Kosmo includes them.
- Add `TextAlignment.taJustified`. Paragraphs with this alignment stretch
  inter-word spaces to fill the measure and use FigDraw's optimal
  (Knuth-Plass) line breaking.
- Add `MarkdownStyle.justifiesParagraphs` to justify Markdown paragraph and
  quote text, and a Kosmo Markdown settings tab that toggles it for Markdown
  and GitHub readers and persists it as `justifyMarkdown`.
- Fix Markdown tables wrapping at about half the available width: the
  column limit measured one character with fixed layout overhead, nearly
  doubling the character width. Tables now fill most of the viewport before
  wrapping cells.
- Shade every other Markdown table body row so wrapped multi-line rows are
  easy to tell apart.
- Hang wrapped Markdown list item lines under the item text instead of the
  left margin, for bullet, ordered, task, and nested lists.
- Fix toolbar icons, such as the Kosmo Git diff refresh button, that could
  vanish in one window after its image atlas was rebuilt while the icon was off
  screen. Render preparation now restores live images missing from a renderer's
  atlas, not only after an atlas generation change.
- Require FigDraw 0.49.0 or newer.
- Reduce CPU time spent rendering text while scrolling Markdown, Git diffs,
  and other viewport-rendered text.
- Reuse glyph layouts when scrolling in the Moe editor and Terminal, and
  decode only the newly exposed scrollback rows during a Terminal scroll.
- Pass `firstLineHeadIndent` and `headIndent` paragraph attributes to FigDraw
  paragraph layout, so wrapped lines keep their indents, and let character
  wrapping break words that have no shaping-safe break point instead of
  overflowing.
- Indent Markdown block quotes and draw their rule-colored bars beside the text,
  so wrapped quote lines stay aligned. Quotes no longer insert `│ ` prefixes into
  the text, and `MarkdownStyle.quotePrefix` is removed.

- Polish the Kosmo GitHub view: use a compact heading scale, nest description
  headings below item titles, and show state, author, date, and the GitHub link
  on one line, with labels and branches as code spans.
- Reduce DirectView setup time by 27–29% in the keyed-row benchmark by trimming
  text-field style lookups and avoiding copies during CSS rule matching.

- Start or extend a Visual selection in the Kosmo editor with Shift+Arrow.

- Remove `MERENDA_BACKGROUND` and its development-control status fields.

- Poll GitHub every three minutes when auto-refresh is enabled to reduce API
  usage across open projects.

- Add Windows 11 Enterprise evaluation setups for bhyve and VirtualBox,
  including virtual TPMs and remote console access.

- Add virtualized DirectView rows for `CollectionView` and `ArrayController`,
  retaining an offscreen active editor and retiring bindings on removal or reuse.
  Reentrant model and selection teardown defers unsafe signal disconnections.
- Materialize collection rows up to half a viewport above and below the visible area;
  visible-index queries continue to report the unbuffered viewport.
- Forward macOS marked-text composition, selection, and candidate geometry between
  the native text input client and the active NimKit editor, including UTF-16 ranges.
  Default marked text inherits the active foreground color while underlined.
- Retain DirectView nodes while flushing bindings so reentrant clearing cannot
  free the active traversal. Guard nil responder conversions during table,
  document-notification, and menu updates.
- Drain separate stdout/stderr pipes for POSIX background commands to avoid
  aliased process-handle cleanup closing a reused descriptor. Combined output
  remains bounded; relative ordering between stdout and stderr is unspecified.
- Pin Moe's POSIX Git launcher fixes, preserving Git markers while avoiding
  aliased handles and temporary changes to the parent process's working directory.

- Preserve non-capturing receiver action handlers on Nim 2.2 when the contextual
  ActionTarget form is also available.

- Require explicit `merenda/nimkit/declarative` or `merenda/nimkit/directviews`
  imports for the experimental view DSLs. Their APIs may change incompatibly.

- Use existing weak ActionTarget receivers with checked controller methods, and
  add explicit DirectView suspension/resumption.
  The lifetime and form examples demonstrate appearance policy and real
  document-owned asynchronous saving without retaining the initiating view.
- Cache intrinsic measurements by default, with `vpCacheIntrinsicSize` for per-view
  opt-out, and combine
  layout feedback reset with ancestor dirty propagation outside transactions.
  Fitting proposals remain uncached; custom intrinsic inputs must invalidate on change.
- Add opt-in typed undo coalescing, explicit gesture boundaries and a total
  undo/redo group limit. See `docs/undo-history.md` for checkpoint and replay
  contracts. The formatted-form experiment demonstrates local/shared drafts,
  explicit acceptance and owned bindings in `examples/form_editors/`.
- Batch DirectView stack ordering and reuse FormView child measurements within
  each layout pass. Synthetic arrangement measurements and their limits are in
  `docs/benchmarks/layout/README.md`.
- Support named property shorthand such as `Button(title = "Remove")` in the
  direct-view DSL, with an optional body. Properties use existing widget setters
  on every body evaluation. The first positional Button argument also updates its
  title; other positional constructor inputs remain creation-only.
- Add keyed collection observations with read-only item/order projections and
  indexed lookup. Both declarative demos now share collection-backed MVC commands,
  validation, undo and stale-drag checks. ViewSpec mounts support owned bindings;
  direct views own reusable component lifetimes without application-managed sessions.
  See `docs/collection-sigils.md` and the declarative guides.
- Add a separate experimental direct-view DSL (`view.viewBody`) with retained
  typed widgets, owned controller/Sigil bindings, and controller-driven text
  editing. The MVC evaluation demo includes validation, undo/redo and detached
  Dragology previews. Keep the ViewSpec prototype for comparison; see
  `docs/declarative-direct-views.md`.
- Preserve keyed CollectionView items through model updates. Table delegates can
  opt into retained hosted cells with `configureCellView`; existing delegates
  continue receiving fresh cells on reload. Owned ArrayController bridges queue
  model refreshes for both containers.

- Add an experimental NimKit declarative view DSL with typed descriptions,
  keyed retained updates, and detached Dragology preview construction. The
  editable task-list demo exercises focus, selection, and callback identity
  across insertion and reorder. See `docs/declarative-views.md`.
  Inline event blocks use weak-receiver ActionTarget adapters; an explicit context
  overload binds row IDs without capturing loop variables.

- Add NimKit's discrete declarative dragging port: model-derived destinations,
  isolated layout/render previews, stable IDs, floating, animated rearrangement,
  cancellation and application-owned undoable commits. Try
  `examples/declarative_drag_demo.nim`; see `docs/declarative-dragging.md` for the
  builder contract and current scope. Mark draggable subtrees with `vpDraggable`
  in `view.properties` and identify them with `view.identifier`.
- Store explicit accessibility-element and accessibility-ignored flags alongside
  view properties, preserving the existing accessibility protocol accessors.

- Guard the window-manager close button (X, Alt+F4) behind the unsaved-editor
  review. Siwin now reports a close request through an ignorable
  `CloseRequestEvent` before destroying the native window on every platform
  (X11 WM_DELETE_WINDOW, Wayland xdg_toplevel and libdecor close, Win32
  WM_CLOSE, Cocoa windowShouldClose:); without a handler the window closes as
  before. NimKit forwards the request to the window delegate's existing
  `windowShouldClose` review, so windows only close when the delegate agrees.
  Kosmo's window lifecycles answer the request with the same Save/Discard/
  Cancel sheet quitting uses: Save writes the closing window's editors,
  asking for a name for untitled ones; Discard forgets the unsaved edits and
  closes; Cancel keeps the window open. Closing a window through the Close
  Window command routes through the same delegate review, and closing the
  primary window now also reviews detached panes of that window's session.
- Review unsaved editors before quitting Kosmo. Quitting through the Kosmo
  menu or the primary quit shortcut now opens a sheet offering to save every
  unsaved editor tab, discard all changes, or cancel quitting. Save writes
  each dirty editor with a file to that file and asks for a name for untitled
  ones through a Save As panel; the first save that is cancelled or fails
  stops quitting. Discard All leaves the files untouched and removes the
  session's preserved recovery copies so nothing is offered for restore on
  the next start. Quitting without unsaved editors terminates immediately.
- Derive the Kosmo settings window's minimum height from its pages' measured
  content, so settings text is never squeezed below the resolved UI font's line
  height at the minimum window size. `KosmoSettingsMinimumHeight` remains the
  floor, so machines with shorter font fallbacks keep the compact minimum. The
  minimum recomputes when the settings content attaches to the window and when
  the window's effective appearance changes, covering font picks that resolve
  only after attachment.
- Show the Kosmo file browser when a command-line file request opens a fresh
  window, such as starting `kosmo <file>`: the new window now keeps its sidebar
  rooted at the opened file's folder instead of showing only an editor pane.

- Share action-target ownership storage across controls, action cells, menus, and
  item models. Add explicit-receiver action adapters with non-capturing handlers
  and zeroing receiver references; Kosmo settings use these adapters, while
  search-bar buttons use named actions on their owning responder.
  Nimdex settings accept a non-owning `KosmoNimdexSettingsDelegate` instead of
  separate action and status closure parameters.

- Share the target pointer across each `BackRefSet`; a registry asserts if
  registered with a second target during its lifetime. Read a `BackRef` target
  with `reference{}` or `reference.target`.

- Give convenience-created Kosmo sessions an explicit lifetime through application
  termination or completion of the event loop with no open windows. Manager links
  are zeroing, and standard application menus dispatch named manager actions.

- Make control, action-cell, menu-item and item-model responder targets
  non-owning zeroing references. `ClosureTarget` assignments retain callbacks;
  statically upcast targets are non-owning. See `docs/design.md` for ownership
  and model migration details.

- Accelerate Control-wheel scrolling in Kosmo's terminal and reader tabs.
- Use GitHub REST endpoints for Kosmo's GitHub view and refresh checks only for
  expanded pull requests.
- Keep terminal search results in scrollback when clicked and give the current
  match a high-contrast highlight.

- Add the macOS Adaptive merenda theme: the macOS Dark structure recolored from
  a shared content palette such as Catppuccin Mocha. Kosmo registers its
  selected editor palette, so the window chrome follows the editor theme and
  recolors live when it changes. Palette types, TOML loading, and discovery
  moved from `contentthemes` into `contentthemepalettes`; `contentthemes`
  re-exports them and keeps the view adapters.

- Show and switch Git branches from the Kosmo file browser.
- Persist the terminal Option/Alt as Meta preference across Kosmo windows and runs.
- Close Kosmo's dialogs together with the window they were opened from: the
  Open, Save As, rename/delete, branch-switch, update, and terminal-error
  dialogs, plus the Merenda Settings panel, now attach as child windows of
  their opening window, and windows expose the link as `addChildWindow`.
  Closing the main window can no longer leave a lone dialog running. Child
  windows own only a lifetime, not a presentation: dismissing a transient
  session (a popup or menu) on the opening window leaves them open, and
  Escape in a child window dismisses the child's own transient session
  instead of the opening window's.

- Bound Kosmo's inactive Markdown preview cache with a 128 MiB logical soft
  budget, keeping visible previews and pending work pinned and sharing
  compatible document owners across panes.
- Share compatible Markdown document parsing and highlighting across views,
  release inactive embedded views, and preserve preview state while asynchronous
  work retires safely.
- Add segmented immutable text-storage views and non-materializing logical
  payload estimates; report terminal background-layout results and
  request-specific retirement progress.
- Avoid copying the entire glyph arrangement for each mixed-wrap paragraph.
- Keep compact per-block Markdown highlight indices instead of retained
  source-string lookup keys, while deduplicating identical worker jobs.

- Reduce terminal search coordinate storage to row mappings and sparse wide-cell
  or combining-cell exceptions while preserving literal and regular-expression
  searches across screen and scrollback.
- Transfer compact interned text styles to background layout workers without
  expanding every style run and re-interning it on the worker.
- Wrap Markdown table cells using UTF-8 and word ranges instead of per-rune
  attribute records, and build overflowing table storage from the table alone.
- Borrow SynEdit tokenizer input during synchronous tokenization instead of
  retaining a temporary owning string copy.
- Intern Markdown builder attributes while assembling text and transfer compact
  style runs into TextStorage without expanding them at the handoff.
- Stream word-boundary string queries and pending-layout glyph-property lookups
  without building a second full UTF-8 buffer and sparse index.
- Map Matter highlight byte endpoints with a small rune cursor, avoiding dense
  per-byte tables even for oversized lines that skip grammar parsing.
- Keep attributed edit deltas for normal TextView string edits instead of full
  document revisions, with compatible snapshot fallbacks for other operations.
  Adjacent grouped edits preserve earlier deltas; undo/redo reconstruct flat text
  rather than retaining every revision.
- Refresh Kosmo Markdown source only when its buffer content version changes,
  avoiding repeated whole-buffer extraction for unchanged previews.
- Build replacement TextStorage strings in one buffer, avoiding full prefix and
  suffix temporaries while preserving rune ranges and snapshot aliasing.
- Coalesce pending Matter highlight requests per buffer and allow one source
  handoff per controller at a time. Moe queues metadata against its existing
  fallback snapshots, preserving immediate fallback colors and cancellation.
- Stream smart-insertion neighbor checks without constructing full UTF-8 indexes
  for the document and insertion, preserving malformed input and storage overrides.

- Add Kitty-style hint mode to Kosmo: `F6` overlays labeled markers on visible
  links and opens the picked one in a browser, `Shift-F6` opens visible file
  locations (including `path:line` and Nim's `path(line, col)`) in the editor,
  `Alt-F6` and `Ctrl-F6` copy visible words and hexadecimal hashes, and
  `Ctrl-Shift-F6` types a visible file location into the focused terminal.
  Markers are prefix-free with the shortest labels at the bottom of the
  screen, Escape or any foreign key cancels, and every action is configurable
  in Settings. A command that finds nothing visible — hashes below the fold,
  insertion without a focused terminal — reports the decline in the window's
  status bar instead of silently doing nothing. The feature works across Moe
  editors, terminal tabs, Markdown previews, the Help
  and GitHub readers, and the Git diff's summary and expanded file sections
  without touching editor state such as LSP hover, completion, or Moe registers.

- Open links on Linux and Windows: the workspace's URL operation only
  supported macOS and silently did nothing elsewhere. It now launches the
  platform's default handler — `xdg-open` or `gio open` on Linux and the BSDs,
  `start` on Windows — detached from the event loop, which also makes terminal
  and GitHub reader links open on those platforms.

- Add NimKit contentthemes: shared palette values, TOML loading, bundled themes,
  and adapters for Markdown, the built-in editor, and terminals. Kosmo keeps all
  Moe engine integration and uses the shared module for content presentation.

- Start Kosmo theme selection on Moe, give the theme picker more horizontal space,
  and add Reset to restore selected items to their themes when Settings opened.

- Search Open VSX for community TextMate grammars instead of relying on GitHub's
  rate-limited VS Code repository API. Install only declared grammar files from
  versioned extension packages and retain existing grammar installations.

- Simplify TextMate grammar settings to an installed list with an Install more
  button that opens a separate search and installation sheet.

- Allow macOS Option characters in terminals by default; Option-as-Meta remains
  available in settings.
- Group Moe themes by appearance and let users sort the theme list.
- Separate the project name from Kosmo's window title with a bullet.
- Let users resize the TextMate grammar search results and available grammar lists.
- Add the Dracula Classic, Shades of Purple, and Dark Orchid Moe themes to Kosmo.
- Group Nimdex status controls and start Nimdex stopped for new configurations.
- Check for Kosmo updates in the background and offer to install newer stable
  releases after the application closes.
- Show each Kosmo theme destination and its current theme in a multi-select table,
  with Select rich text and Select all shortcuts for applying themes together.

- Add light and dark reader controls to Markdown, Git diff, GitHub, and Help tab
  context menus, keeping each rich-text theme choice independent.

- Add a `Focus Tool Toolbar` shortcut (`F5`, plus `Command-Control-T` on macOS,
  where the F-key row doubles as media keys) that toggles keyboard focus between
  a Kosmo tool's content and its own toolbar controls (Git diff, GitHub,
  Markdown preview, file browser, and Find in Files), falling back to the first
  enabled control when a refresh button is unavailable, and leaving the key free
  for terminal programs and source tabs without a toolbar. The action also works
  from detached windows and appears in the Window menu, which deliberately gives
  it no key equivalent so the menu never consumes F5 on behalf of a focused
  terminal program.
- Add a `Toggle Markdown Source` shortcut (`Command-Shift-M` on macOS,
  `Control-Shift-M` elsewhere) that switches the selected Markdown tab between
  the pretty preview and the editable source, matching the existing `</>` button.
- Add a right click menu to Kosmo's editor tabs with Close, Close others, and
  Duplicate right and Duplicate below actions. Right clicking an etab pops a menu
  anchored at the tab; Close runs the standard close flow for the clicked tab,
  Close others closes every other eligible editor tab of every pane while keeping
  the clicked one and resumes after an accepted unsaved-changes confirmation, and
  the duplicate options split the clicked etab's editor and file into a new pane
  to the right or below. Clicks outside a tab keep the standard dispatch.
- Add an experimental FigDraw software renderer switch for Siwin windows.
- Publish a separate Windows software-rendered Kosmo build.
- On Windows, probe Vulkan before transferring rendering to a worker and fall back
  to OpenGL or software rendering when graphics initialization fails.

- Keep caret clicks accurate at large layout coordinates: rounded midpoint
  ties choose the lower text index, neighboring clicks choose the nearest
  caret, and exact caret hits keep priority.

- Center the open file dialog on its parent window even when the parent sits
  on a monitor with negative desktop coordinates: monitors left of or above
  the primary display have negative origins, so the centered frame is
  deliberately not clamped to zero.

- Display multiline, styled language-server hover information in editor tooltips.

- Show language-server hover information in editor tooltips without moving the cursor.

- Configure and connect Nimdex from Kosmo Settings.

- Show Nimdex indexing progress beside the editor input mode selector.

- Keep Kosmo's main window where it is when the open file dialog closes: raising
  an already mapped window forces the window manager to focus it by unmapping
  and remapping it, which applied the window manager's placement again. The
  window's actual position is re-asserted after the remap.

- Navigate the etabs of a pane with several editor tabs using the arrow keys:
  `<left>` and `<right>` on a focused etab strip select the previous or next
  etab and only navigate the split panes at the first or last etab, keeping
  the spatial navigation between splits intact. In the editor's normal mode
  `<tab>` and `<shift>-<tab>` return to the pane's own etab strip instead of
  jumping to the next split's strip or another ui element.

- Bundle dark and light Moe themes from ten popular Neovim theme families, plus Solarized.

- Choose themes for Moe, terminals, or both from Kosmo settings, with separate saved choices.

- Load Vulkan on demand so Kosmo can fall back to OpenGL when the driver is absent.

- Link MinGW runtimes statically into Windows executables and verify the release
  executable's imports. Shared text libraries retain their bundled dependencies.

- Recommend Linux text-rendering packages after installing a shared build,
  with commands for Debian/Ubuntu, Arch, and Fedora.

- Log Kosmo's selected text backend and explain missing or outdated native text libraries.

- Make `nim install_kosmo` use macOS CI's runtime-loaded HarfBuzz/FriBidi
  libraries, bundled and signed inside the app with their license notices.

- Use FigDraw 0.46.3 and Harfbuzzy 0.6.0 for optional runtime text-library
  loading. Kosmo uses HarfBuzz shaping and automatic system-font fallback when
  supported libraries are present, and Pixie otherwise. Preserve native shaping
  in static builds and update bundled-library overrides for macOS and Windows.
- Switch Windows CI examples and Kosmo releases back to MinGW-w64 GCC. Bundle
  the UCRT64 text DLLs and their dependencies, retain DWARF debug information,
  and check startup without compiler tools on `PATH`. Update Siwin for FigDraw's
  Windows Vulkan-to-OpenGL fallback API. Remove the private patched Nim installer
  and its fork-specific atomics checks; Windows builds use the official compiler.

## 0.29.3

- Prefer opening editor tabs in a pane not displaying a terminal, with a Kosmo
  Settings option to always use the active pane.

- Open working-tree files directly from their Git diff headers in Kosmo.

- Document that installing dependencies needs a newer Atlas than the one bundled
  with Nim 2.2.12.
- Build bundled HarfBuzz/FriBidi libraries with Zig for static Linux musl
  releases.
- Require FigDraw 0.46.3 or newer and update Siwin for Windows presentation,
  retaining background development windows. Build bundled HarfBuzz/FriBidi
  libraries with Zig for static Linux musl releases.
- Open a pull request's base-to-head comparison in Kosmo from its GitHub view.
  Fetch PR refs in the background, including fork PRs, without changing the working branch.

## 0.29.2

- Fix terminal underline artifacts and cursor jumps in Claude Code by updating
  Terminex's handling of private keyboard control sequences.
- Keep Backspace and cursor movement in the focused terminal search field instead
  of forwarding those keys to the running terminal process.
- Handle large numeric terminal parameters, colon colors, ignored escape strings,
  and saved cursor state safely through the updated Terminex parser.

## 0.29.1

- Publish Linux, FreeBSD, and macOS release assets without waiting for Windows,
  then add Windows in a separate upload job while preserving the shared checksum list.

- Keep Git diff toolbar symbols visible in Punch's compact buttons. Give the
  GitHub viewer the same Refresh icon at the toolbar's right edge.

- Keep separate Git diff viewers for different projects, including detached windows.
  Reuse each project's viewer and refresh all open viewers without retargeting another project.

- Open existing terminal file paths in Kosmo with Command-click on macOS or
  Control-click on Linux and Windows. Support `filename:line:column` and Nim's
  `filename(line, column)` / `filename(line)` diagnostics in both terminal links
  and CLI arguments, including forwarded and background launches. Resolve terminal
  paths using the terminal's directory and support OSC file hyperlinks.

- Prevent stuck modifiers after macOS screenshot capture by using refreshed native
  modifier flags instead of stale cached key presses.

## 0.29.0

- Let Kosmo’s focused file tree use unmodified `h/j/k/l` as left/down/up/right
  arrows while keeping filter typing and shifted display shortcuts intact.

- Move Kosmo Git diff’s Working Tree choice into the ending revision-state menu.
  Show `^*` on its button and the checked-out branch in the branch selector.
  Choosing another branch returns to its tip; choosing Working Tree returns to
  the checked-out branch.

- Close the focused auxiliary window when using Kosmo’s close shortcuts or menu
  actions, including Merenda Settings and Kosmo Settings.

- Add the Punch theme, adapted from RUI2, with cream and orange colors, thick ink
  outlines, bold uppercase button captions, and hard shadows that depress on press.
  Select it in Settings or with `NIMKIT_THEME=punch`. Keep combo box arrow panels
  inside thick borders so the accent fill preserves the surrounding outline, and
  inset dropdown rows to preserve the popup border and rounded corners.
- Keep Peachy button hover and accent hover colors in its warm palette instead of
  inheriting Aqua blue, including Kosmo’s Git diff refresh button.

- Duplicate the HTML GUI demo with NIF interface and stylesheet files, preserving
  its preferences, Preview/Reset actions, theme switching, and About window. The
  theme uses native selector nodes, numeric lengths, keywords, and token references.
  Use the optional `nifDemo` Atlas feature with OpenParser 0.4.1 or newer. NIF
  numbers support hexadecimal, octal, binary, and digit separators; quoted strings
  accept literal `#`, `:`, and `;`. Restore the working example vocabulary and
  preserve short colors, leading zeros, and alpha in hexadecimal color literals.
  Add a matching shorthand demo with native widget properties, ComboBox options,
  and line-based style rules with grouped borders, chrome, and token references.

- Move NimKit table modules into `nimkit/tables/`. Direct module imports now use
  `nimkit/tables/tableviews` and `nimkit/tables/tablebasics`; `merenda/nimkit`
  continues to export the public table APIs.

- Route development control through Sigils JSON-RPC selectors and dispatcher over
  the private Unix socket. Keep asynchronous captures behind bounded result handles
  and allow modal callbacks or shutdown to reenter polling safely.
- Add `merenda-dev theme-load --file PATH` and `theme-reload` for live CSS changes.
  Add Refresh theme below the font choice in Merenda Settings to reread the selected
  bundled theme's CSS inheritance chain while preserving fonts. Failed loads keep
  the current appearance. `MERENDA_THEME_CSS_DIR` selects an alternate source directory.

- Add opt-in `-d:merenda.devControl` automation with explicit PID/socket addressing,
  renderer PNG screenshots, window inspection, pointer/key/text input, and a small
  CLI suitable for future MCP adapters.
- Add `MERENDA_BACKGROUND=1` nonactivating development presentation on macOS and
  Windows through a pinned Siwin update.

## 0.28.0

- Let locally signed macOS apps load their bundled text libraries. Check startup
  after signing and through the installed command to catch loader failures.
  Statically link HarfBuzz and FriBidi when installing with `nim install_kosmo`.

- Build Windows Kosmo releases and examples with MSVC. Use the Windows SDK
  resource compiler, ship the matching PDB, and keep Nim stack traces with
  function names and source lines in place of GNU libbacktrace on MSVC.
  Use Sigils 0.32.0 and a private Nim 2.2.10 compiler built with pinned,
  checksum-verified fixes for MSVC atomic exchange, compare-and-swap,
  arithmetic operations, and large ARC/ORC string literals in embedded assets.
  Invoke MSVC directly from its Developer shell so large linker response files
  remain within Windows' command-line limit.

- Enable FigDraw's `textBackendHarfbuzzy` Atlas feature in `merenda.nimble` so
  this checkout and downstream Merenda apps use HarfBuzz text rendering and
  automatic system-font fallback. Require released FigDraw 0.45.0 and Harfbuzzy
  0.3.0 for dynamic and static builds. Previously HarfBuzz was installed as a dependency,
  but FigDraw still selected Pixie, leaving automatic fallback disabled. Missing
  glyphs in the editor, terminal, and other text views can now use system fonts,
  including checkbox symbols absent from the bundled Nerd Font. Initialize fallback
  on background text-layout threads as well as the main thread.

- Render Markdown task lists with ☐ for `[ ]`, ☑ for `[x]` or `[X]`, and ☒ for
  `[-]`, preserving nested lists, numbering, and inline formatting.

- Match split divider fills, edges, and grips to each bundled theme's palette,
  including the dark Nebula, Peachy, and Synthwave83 themes.

- Tone down Aqua status labels with muted sage-gray surfaces, quieter shadows,
  and darker text.

- Give thin SplitView dividers an 8-pixel grab area, including macOS and macOS
  Dark, so dragging near either pane edge resizes the split reliably.

- Support CSS variable fallbacks such as `var(--accent, royalblue)`, including
  nested fallbacks, composite values, and empty substitutions. Revalidate them
  when root variables change while retaining cycle and expansion limits.

- Run Kosmo's GitHub CLI through the user's login shell on macOS and Linux, so
  apps opened from the desktop can find `gh` installed through shell profiles.
  Preserve the project directory and noninteractive GitHub settings after startup.
- Split Git diff comparison controls into branch and history dropdowns, with
  an ellipsis between the two sides. Keep branch menus free of ancestor entries,
  preserve history depth when switching branches, and wrap the toolbar in narrow
  panes so history values stay visible.

- Add Cmd-J (Ctrl-J with the platform shortcut profile on Windows/Linux) to
  focus an existing terminal, including hidden tabs and detached windows, or
  open a terminal in the nearest pane to the right. Create a right split when
  no pane is available. Keep New Terminal available for additional terminals.

- Draw the Git diff refresh control with a vector icon so it remains visible
  with every UI font, and fit Auto-refresh's label and switch to their content
  with a smaller gap.

- Keep the status-bar keymode tied to the global editor key-routing policy,
  mapping Vim and Hybrid to Moe and Native to normal. Opening read-only viewers
  and toggling forced text entry preserve the selected keymode.

- Reserve popup menu columns for checkmarks, shortcuts, and submenu indicators
  so they do not overlap titles. Measure menu contents instead of forcing small
  menus to be 180 pixels wide.

- Show project-relative paths in Find in Files tooltips, including match locations
  and Load more rows. Use the closest project root in workspaces with multiple roots.

- Use compact +, -, and refresh controls on the right of Kosmo's Git diff toolbar,
  with Auto-refresh beside Refresh at the far right and descriptive tooltips and
  accessibility labels. Leave enough text space for the action symbols to render.

- Keep hosted table controls at their cell size when sibling labels update,
  preventing Inspect buttons and state fields from shrinking until another interaction.

- Add a keymode popup at the bottom right of Kosmo's status bar to switch between
  Moe/Vim modal editing and normal text entry with native editing shortcuts.
  Use a compact menu that opens upward, and keep its checked selection synchronized
  with Settings and detached editor windows.

- Add a Windows VirtualBox test setup, matching Guest Additions, an OpenGL 3.3
  console probe, and guards against concurrent bhyve operation. Document the
  failed GPU acceleration test with the FreeBSD 7.2.20 packages.
- Add a reproducible Windows Server evaluation VM setup for bhyve, with
  unattended installation, private RDP/SSH access, ZFS reset helpers, and GPU
  passthrough configuration and verification instructions.
- Extract table value types, sizing records, and data helpers into
  `nimkit/containers/tablebasics`. Existing TableView and NimKit imports continue
  to expose the public table APIs.
- Group TableView options into an enum set and row selection into a value object,
  preserving existing property setters, selection notifications, and defaults.
- Share typed collection storage, identity indexes, arrangement caching, and
  mutation invalidation between NimKit TableModel and ArrayController. Repeated
  controller lookups now reuse the filtered/sorted arrangement until a model
  mutation; public model APIs, typed edit writeback, and notifications remain
  available. Reassign a filter after changing external state captured by it.
- Maintain shared collection identity indexes during mutations, allocate them
  only for identity queries, and reuse arrangement storage. Cached reads and
  unsorted refreshes avoid comparator closure allocations. Field projections
  borrow values instead of creating temporary ObjectValue copies.
- Keep arranged identity lookups proportional to visible items: defer hidden
  source identities and use generation stamps to discard stale visible positions.

## 0.27.6

- Focus the displayed document when clicking passive areas in a pane's content,
  including GitHub and Git diff readers beside a focused terminal.

- Show project-relative file paths in file-tree hover tooltips, preserving Git
  status details and using the same closest project root as Copy Relative Path.
  Connect outline item tooltips to NimKit's shared hover display.

- Keep editor Find scoped to its pane, including its query, highlights, errors,
  and match navigation when other panes repaint or search the same buffer.
  Closing Find in one pane preserves the other panes' searches. Switching tabs
  rechecks matches without moving the restored cursor.

- End Moe's active Visual selection before GUI Find moves to a match, so copying
  selected text into Find does not select the intervening document text.

- Resolve internal layout anchors after manual containers resize their content,
  keeping nested widgets in the same layout pass without repeated global layout.

- Compose reusable search bars with standard Box and StackView layout. Let hosts
  choose floating or embedded placement, measure expanded and error states from
  their content, and keep floating bars within narrow panes.

- Keep Git diff document navigation out of focused search controls, so Tab and
  arrow keys preserve query focus and caret movement after pasting.

- Keep StackView keyboard traversal aligned with arranged insertion and reordering
  without detaching focused controls.

- Keep pasted text in ordinary text fields at the field's font and color, isolate
  undo history between editing sessions, and use shared text-view mouse selection
  so dragging over text replaces the selected range correctly.

- Add Copy Full Path and Copy Relative Path to Kosmo's file-tree context menu.
  Relative paths use the closest containing project root, including nested roots.

- Let Kosmo's Files/Find sidebar shrink to 128 points, 20% narrower than before.

- Include the visible Files or Find sidebar in Kosmo's Ctrl-W h/l pane focus
  navigation, including Control and arrow aliases. Keep the selected sidebar tab
  and search text, and use Ctrl-W l to return to the adjacent editor or terminal.

- Add "Remove Project Root" to Kosmo's file-tree context menu. Removing a root
  updates the browser, Quick Open, file search, and Git monitoring while keeping
  its files and open tabs.

## 0.27.5

- Start the GitHub viewer with Issues and Pull Requests expanded and individual
  items collapsed. Preserve user expansion choices across refreshes and filters.

- Support Copy and Select All in Kosmo's Markdown, GitHub, Git diff, Help,
  Command Output, and custom document views. Route clipboard shortcuts to the
  focused content, allow Paste in editable views, and keep unsupported edits in
  readers from reaching hidden editor buffers.
- Use installed TextMate grammars, including SQL, for Markdown code fences and
  Git diff highlighting. Resolve installed filename and extension associations,
  load included grammars, and refresh open viewers and cached previews after
  installing a grammar in Settings.

## 0.27.4

- Route Kosmo's copy, cut, paste, select-all, undo, and redo shortcuts to the
  focused search or replacement field. Preserve literal whitespace in search
  queries and replacements when tabbing through controls or expanding Replace.

## 0.27.3

- Keep ordinary clicks between Kosmo editor panes from starting a text
  selection, and align the first visible line after keyboard navigation
  following fractional wheel scrolling.

- Prevent Kosmo editor panes from briefly displaying another buffer when
  switching focus or editing. Pane rendering consumes delivered highlighting
  results without dispatching callbacks that can redraw another pane midway
  through the frame.

- Use Moe's Matter semantic scope mappings to distinguish HTML/custom element
  names, attributes, CSS selectors and common language values in existing themes.
  Preserve preprocessor colors for C/C++ pragmas and string colors for regex
  captures and format placeholders. Adapt Kosmo pane snapshots and Select All to
  Moe's window-owned visual selection API, preserving the cursor and preferred
  column across pane switches.

- Keep the open state during menubar arrow navigation: `<left>`/`<right>` between
  menu bar buttons only move the highlight while the current menu is closed, and
  open the next or previous menu while the current menu is open. Opening menus
  with `<enter>`/`<down>` and tab navigation are unchanged.
- Navigate Kosmo editor split panes with the arrow keys from a focused etab
  strip: `<right>`/`<left>` move to the nearest pane column to the right or
  left (same row preferred, topmost or leftmost pane on ties; a pane spanning
  several rows or columns always targets the topmost or leftmost pane of the
  nearest column) and exit to the next/previous ui element outside the pane at
  the edges, while `<down>`/`<up>` move within a pane column and
  do nothing when there is no vertical neighbor. Arrow keys inside editor text
  keep moving the cursor.
- Keep `<tab>` order after splits following the visual pane layout left to
  right: `SplitView.insertPane` now inserts the pane's view at the matching
  subview position instead of appending it, so the window key view loop (and
  accessibility order) matches the rendered pane order.
- Keep `<tab>` out of Kosmo moe editor panes: from a selected etab it cycles the
  tab selection (`<shift><tab>` backwards) while keeping focus on the strip and
  falls through to the next or previous ui element at the ends, and `<return>`
  enters the editor. In the editor's normal mode `<tab>`/`<shift><tab>` cycle to
  the next/previous ui element, returning to the pane's etab strip. The selected
  etab now highlights only while its pane has keyboard focus, so cycling into
  the menubar or another ui element outside the pane unhighlights it until the
  pane is entered again.

## 0.27.0

- Add GUI resource markup with HTML5 syntax, `nk-` native elements, application
  widget tags, and independent windows inside `nk-main`. Use attributes for typed
  native properties, retain useful HTML control/text shorthands, and validate
  resource IDs, references, load limits, and unsupported syntax. Reuse the existing
  resource model, construction, CBOR serialization, and Tekton preview. Include a
  styled preferences demo using `input`, `span`, and `select`, with compact controls,
  custom/built-in CSS selection, Preview/Reset actions, and a second About window.
  Preserve combo option values, selection, and explicit label overrides during
  resource edits with shared setter ordering and preview replacement when needed.
  Use `nk-view`, `nk-stack-view`, and native `nk-box`/`nk-group` grouping. Box
  resources now own at most one explicit content root; wrap multiple controls in
  a stack. Inherit child hooks/limits and preserve content styling on reattachment.

- Require Matter 0.6.0 or newer and include NIF in Kosmo's built-in language list
  with automatic syntax highlighting for `.nif` files.

- Keep box/group captions readable when switching CSS themes by following the
  active palette's text foreground instead of inheriting Aqua's dark caption color.

- Share immutable theme storage across Theme and Appearance copies, avoiding
  duplicated CSS rule tables and indexes in widget caches. Preserve isolated
  builder edits and mutable copies returned by snapshot accessors.

- Preserve CSS custom-property syntax until use, keeping keywords and units
  consistent with literal declarations and native typed resources. Normalize
  property names before validation, compile shared declarations and diagnostics
  in one pass, and combine repeated bundled CSS blocks. Remove obsolete
  `hasCss`, `cssMetricStates` and `cssMetricsChange` APIs; use `metricStates` and
  `metricsChange` for state-dependent sizing.

- Implement all bundled NimKit themes as embedded CSS with shared widget
  defaults. Unify CSS and programmatic styling precedence, token names and
  state metric invalidation; retain typed ThemeBuilder and Appearance overrides.
  Compile typed declarations once per immutable snapshot and cache bundled
  themes. Support two/three-stop linear gradients and composite variables in
  padding, radii, sizes and shadows. Uniform programmatic radii now replace
  earlier per-corner values consistently.

- Add CSS theming through Stylus 0.1.5 with role/id/class/state selectors,
  declaration-level specificity and importance, typed root variables, explicit
  reloads, and source diagnostics. Style existing control colors, fonts, padding,
  borders, corners, shadows and focus metrics without replacing the native theme;
  CSS metric state changes relayout controls and preserve hover color animation.
  Support edge pins, preferred/percentage dimensions, required min/max bounds and
  scoped sibling/parent/self anchor equations with native solver priorities.
  Expose more control-specific properties and StackView/GridView layout metrics.
  Diagnose container ownership conflicts and invalid runtime targets; retain
  finite geometry and the layout cache on failed solves and fitting measurements.
  Include a stylesheet preview example and CSS theming guide.

- Keep Markdown code block backgrounds visible in Kosmo editor mode while
  asynchronous highlighting catches up with typing, line edits, and undo.
- Highlight and scroll to clicked global file-search matches in Kosmo Markdown
  previews, including results opened while the preview is still loading.

- Share smooth arrow/page keyboard scrolling across NimKit scroll containers
  and read-only text views, including Kosmo Markdown, GitHub and Git diff readers.
  Preserve editable text cursor movement and pass vertical keys through embedded
  horizontal scrollers. Markdown j/k now select visible headings and paragraphs;
  Enter expands or collapses their section and keeps its heading selected.

- Default Kosmo terminals to Hybrid shortcut routing: use Ctrl-W pane chords
  and arrow continuations for splits and navigation, and Ctrl-C/Ctrl-V for
  copy/paste on Linux and Windows. Ctrl-backslash quotes the next shortcut,
  including complete pane chords. Add a persisted Terminal input selector for
  Hybrid or Raw shortcuts, applying changes to current and future terminals.
  Consume printable pane shortcut text before focus changes, so switching from
  an editor or Markdown preview to a terminal does not type the continuation.
  Directional pane shortcuts follow aligned neighboring edges in nested splits.

- Support Reni regular expressions through the `.*` toggle in Kosmo terminal,
  Markdown, GitHub, and Git diff views, the Files filter, Quick Open, and VS Code
  grammar search. Share matching with editor and file search, preserve Unicode
  text and terminal cell positions, and report invalid patterns without stale
  results. Literal viewer matches now follow Reni's nonoverlapping scan.
- Center terminal search matches when history permits, while keeping matches
  near the end of the history at the bottom.
- Expose reusable NimKit `SearchBar` and `TextSearchController` components with
  text-source adapters and optional validated capture replacement hooks.

- Add a searchable GitHub issues and pull requests Markdown tab to Kosmo's File
  menu, backed by `gh` in the selected project repository. Include state and item
  filters, descriptions and metadata, clickable section headings with browser
  links below them, manual refresh, fetch limits, PR job status and details links,
  persistent section expansion across refreshes, optional automatic refresh every
  30 seconds, and cancellable background commands with explicit error messages.

- Reduce Kosmo file-tree indentation to 10 points per level and make it
  configurable with `fileTreeIndentation` in `config.json`.

- Allow `addArrangedSubview` to mix views and `(view, sizingPolicy)` pairs in
  one call.

- Let the todo table example fill the available window space between its input
  and bottom controls.

- Draw checkbox focus rings outside the indicator in every theme, keeping the
  checkmark and checkbox interior clear without increasing layout spacing.

- Let custom layout callbacks assign descendant frames with the ordinary `frame`
  setter without creating layout feedback. Changes outside layout, or to self,
  ancestors, and unrelated views, still invalidate layout normally.

- Stop repeated layout feedback in the draggable todo example by applying
  checkbox frames as container layout output.

- Keep Markdown parsing and streamed syntax highlighting working under `nim ic`
  by using consistent Variant type IDs for threaded worker payloads.

- Preserve Tekton inspector edits under `nim ic`, including string, boolean,
  color, geometry, and invalid text payloads in the resource document.

- Update Moe to `2ad904c1` and bridge its read/write hooks, asynchronous work,
  and targeted buffer deletion into Kosmo. Route hook/build output and `:jobs`
  to a reusable native document, and shell/manual/terminal commands to native
  terminal tabs. Keep background work and visible status updates running when
  Git monitoring is disabled, and cancel/reap hook processes on editor close.
- Keep native Undo/Redo working during ordinary and forced Input transactions.
  Synchronize Vim clipboard registers with the native pasteboard, preserve
  linewise puts, and stop mapping replay after an intercepted native close.
- Make `:wq`, `:x`, and `ZZ` save and close the selected native tab without
  shutting down Moe or rejecting unrelated unsaved tabs. Resolve `:bd` targets
  by stable buffer number or filename and remove their native pane projections.
- Use Moe's undoable reload and post-reload bookkeeping for native workspace
  replacements, including refreshed EditorConfig, LSP, and conflict state.
- Checkpoint unsaved Kosmo buffers into a host-owned recovery store. Show
  preserved work in a native Recovered Work tab with undoable Restore and
  confirmed Discard actions; remove live checkpoints on a clean close.

- Resolve the Git diff panel's key-equivalent selector explicitly so Kosmo builds
  with Nim devel when menu and window procedures use the same name.

- Let standalone Kosmo connect to a TCP LSP endpoint by setting `nimLspCommand`
  to `tcp://host:port`, forwarding framed protocol bytes through its LSP child
  process and closing the connection when the session ends.
- Document Nimdex 0.1.2's `--lsp-listen` setup, default `nim ic` compiler
  requirements, and daemon logging. Initialize LSP with the editor's project
  directory and verify reconnects to a persistent listener with fresh sessions.
- Route menu navigation keys to the active popup before the focused panel.
  Keep up/down movement within the current menu and submenu, and move left/right
  through the visible menubar order consistently, fixing Kosmo issues #129 and #130.
  Tab and Shift+Tab close the active popup and cycle key focus through the
  menu bar buttons, opening each menu as focus reaches it, and continue with
  the remaining key views past the menu bar. Arrow navigation between menus
  moves key focus with the open menu, and menu bar buttons draw a focus ring
  while they hold visible keyboard focus, resolving its color from the
  theme's focus ring color token like the other controls.
- Keep Tab and Shift+Tab moving focus after combo-box and context-menu popup
  dismissal, and preserve normal key-view traversal for popup lists without a
  custom Tab handler.

- Move reusable terminal sessions, Sigils commands, RChan snapshots, and the
  dedicated worker dispatcher into Terminex 0.4.0's optional threaded adapter.
  NimKit retains viewports, rendering, and native event-loop integration; the
  Terminex parser, synchronous PTY API, and snapshot helpers also work without
  Sigils or threads.

- Keep terminal updates and animation deadlines running during native macOS menu
  tracking and modal panels. Rearm worker wake notifications consumed by AppKit
  so opening About does not leave terminals updating in slow chunks afterward.
- Give terminal workers exclusive session ownership. Send commands through Sigils
  and transfer bounded, owned snapshots through RChan, removing parser mutexes
  and UI lock-priority retries. Keep parsing independent of presentation while
  transferring only newly retained history. All view sessions use this worker
  path, including offline parsing and Windows builds; native Windows PTY startup
  still needs a ConPTY backend in Terminex.
- Track deferred terminal UI callbacks with `BackRef` so queued work cannot
  dereference a destroyed view during ORC collection.
- Terminal view mutations are now asynchronous. Use `newTerminalViewSession()` or
  `spawnTerminalViewSession()` instead of passing raw Terminex sessions to views.
  Queries return the last received snapshot; `poll()` consumes available updates,
  and `pendingCommands()` reports outstanding commands. Closing marks the facade
  closed immediately and queues process cleanup on the worker.

- Batch matching terminal glyph styles within each changed row and skip blank
  glyphs while retaining their backgrounds and decorations. Defer frame
  construction while the renderer is occupied, and schedule the first terminal
  update after idle without an extra batching delay.

- Make `BackRef` a reference object with shared registrations and independent
  rebinding. Read and assign targets through `handle.target`, replacing `handle[]`.
- Save Kosmo configuration and Tekton resource documents through checked
  temporary files and atomic replacement, preserving existing contents when a
  write or close fails.
- Keep generated layout equations from retaining views and give back references
  stable registrations across returns, copies, and sequence moves, so laid-out
  standalone and detached trees release under ARC and ORC.
- Apply streamed Markdown syntax colors with indexed range updates and local
  run changes, preserving quote styles, undo, and edit notifications while
  reducing work on large documents.
- Pin Moe to upstream develop at `22c74002`, including the host result hook
  merged in PR #3332, so Ex commands, runtime mappings, and Filer split-open
  requests can use Kosmo's document tabs and dock panes.
- Route `:split`/`:vsplit` and `:new`/`:vnew` to Kosmo panes, preserving the
  source buffer and cursor. Keep interactive Config state in a reusable tab
  without a hidden Moe split, and honor Moe runtime mappings for Ctrl-W.
- Dispatch ambiguous Moe key mappings from Kosmo's idle poll when their
  configured timeout expires.
- Consolidate macOS workspace watches into FSEvents streams for whole trees,
  preventing nested folders in multiple projects from exhausting dmon's global
  watch limit. Deduplicate roots, report fallback causes and uncovered paths,
  and retry registration when missing directories or capacity become available.
- Keep Tab and Shift-Tab in Kosmo editor search controls from reaching the
  underlying editor's insert, replace, or command mode.
- Add configurable FigDraw backdrop blur to Box containers and use it behind
  Kosmo's search overlay, with a themed tint for readable controls.
- Render push-button toggle state consistently and give enabled search regex
  buttons a pressed accent appearance. Support vector icons in standard Buttons
  so search disclosure and navigation arrows remain visible across fonts.
- Use standard text fields, buttons, and Box chrome in Kosmo search panels.
  Fix replacement-field clicks and placeholder alignment, put the expression
  toggle first after the query in tab order, and contain overlay clicks.
- Add TextField placeholders and compact toolbar styling for Buttons.
- Add an opt-in `.*` mode for Reni expressions and replacement captures in Kosmo
  editor and file search. Default both fields to literal text; validate capture
  templates before editing, handle engine limits, and render matches in Kosmo
  without modifying the Moe dependency.
- Default Kosmo editor and file search to compact search-only controls. Reveal
  replacement with the disclosure chevron or by adding Option/Alt to the search
  shortcut; regular search shortcuts collapse replacement and preserve the query.
- Add replacement of search matches to Kosmo editor panes and Find in Files,
  with grouped editor undo, checked atomic file saves, stale-result validation,
  and protection for unsaved buffers.
- Add plain-text search to Markdown and Git diff viewers, including collapsed diff
  sections, and center editor search matches through Kosmo's Moe adapter.

- Pause automatic layout retries after sixteen consecutive unsettled NimKit
  transactions, retaining the warning at three cycles and the pending work.
  Per-root feedback limits are configurable; new external layout input retries
  blocked roots without letting layout callbacks reset their own limit.
- Add `nim install_kosmo` to build and install the current checkout as a complete
  macOS app bundle, using the release icon and resources.
- Read terminal output in bounded application-frame work and coalesce grid
  updates on fixed deadlines, keeping input and rendering responsive during
  output bursts without adding a continuous idle frame timer.
- Stop polling healthy idle PTYs; retain readiness notifications and slow
  maintenance for cursor blinking, pending input, and exit after hangup.
- Add an opt-in native terminal timing trace and standalone/Kosmo benchmarks.
  The terminal scheduler uses Terminex's budgeted polling and EOF distinction.
- Keep Kosmo terminal clipboard shortcuts on the focused terminal when window
  shortcuts use the same keys, and pass bare Ctrl+A/C/X/V through as terminal
  input even where the window binds those keys to editing commands.

- Refresh cached MonoText rows when horizontal scrolling exposes new columns,
  and recapture drawing slots that depend on changed view bounds.
- Transfer only changed scroll transforms and view ordering to the renderer,
  including correct placement of retained explicit drawing layers.
- Reuse Git diff section geometry while scrolling and avoid invalidating
  unchanged headers, including offscreen headers.
- Keep opened Git diff sections loaded when they scroll out of view, preserving
  selection and layout until collapse. Large diffs still require an explicit open.
- Preserve the file browser's pixel scroll position across filesystem and Git
  refreshes, including partially visible selected rows and the end of the list.
  Keep the same files and selection in place when rows above the viewport change.
- Stream Matter syntax colors into Moe in bounded row batches, retaining
  multiline state and rejecting results from superseded edits.
- Display Markdown structure before code highlighting completes, then patch
  code colors in place while preserving selection and embedded code views.
- Reuse cached text layout for color-only edits and refresh visible glyph colors
  without reshaping text or replacing shared glyph geometry.
- Use Matter 0.5.1's ARC ownership fix so discarded highlighting caches release
  recursive compiled grammars, including grammars retained by saved jobs.
- Release streamed code source copies promptly, map unquoted Markdown code with
  one range, and index code presentations by their highlighting request.
- Decorate URI underlines within incoming Kosmo highlighting batches to avoid
  repeatedly copying the completed highlight prefix.

- Blink the terminal cursor only while its view and window are focused, and avoid
  rebuilding the terminal grid when only the cursor changes.
- Watch terminal PTY readiness on POSIX instead of polling every animation frame,
  retaining a slower maintenance tick for blinking, pending input, and child exit.
  Release watch descriptors when terminals close, change sessions, or detach.

- Drain temporary macOS menu and application-frame objects promptly, preventing
  long-running Kosmo sessions from retaining old native menus and growing by
  tens of gigabytes.
- Preserve unchanged Window-menu entries during keyboard shortcut checks instead
  of repeatedly rebuilding the native menu bar.
- Open Moe's `:config` viewer in a reusable Kosmo document tab, and show files
  opened with `:e` in native document tabs.
- Keep file previews and initial blank buffers owned by their pane when opening
  files from the sidebar or search, and reuse tabs already open in another pane.
- Make `kosmo --bg` open paths in a detached new instance, add foreground
  `--new`, and accept `-v` as an alias for `--version`.
- Move Kosmo's Files and Find controls into a taller status bar and let the
  sidebar collapse while preserving its width and using the active theme accent.
- Keep Kosmo's status text clear of the Files and Find icons.
- Let Kosmo launch a configured Nim language server through Moe's LSP client.
- Close unrelated inherited descriptors before the configured Nim server starts.
- Poll Git child output without waiting for inherited pipe writers to close.
- Release text views and active field editors after their owning windows close,
  clearing generated layout references and circular keyboard-navigation links.
- Keep layout-constraint view links non-owning so dismissed dialog content is
  released without discarding constraints needed by reusable windows.
- Use FigDraw 0.43.0 for render ownership and native window teardown.
- Expand Open and Save dialogs with a resizable file browser and fix closing
  edited Kosmo tabs after Discard.

## 0.22.0

- Disconnect stopped animation clocks before releasing their shared-thread proxies.
- Release closed panel button actions and response callbacks to avoid retaining
  dismissed dialog windows and their owners.
- Use the FigDraw 0.43.0 release for render ownership and GPU completion.
- Keep Kosmo window shortcuts available while a terminal tab has focus.
- Reject native control-character text events on X11, Wayland, and Windows to
  avoid duplicate editor input after Return and Delete key events.
- Share immutable UTF-8 text snapshots across NimKit text storage and FigDraw
  layout while preserving rune-based public APIs.
- Store styled text as byte and rune ranges with compact style IDs and sparse
  rune and line checkpoints.
- Add diagnostic RSS output to the large NimKit styled-text regression test.
- Avoid storage and TextView undo snapshots when undo is disabled; retain one
  prepared snapshot per grouped edit and report undo-mode RSS diagnostics.
- Apply syntax colors in one compact run-table edit, retokenize safe single-line
  changes locally, and use endpoint cursors instead of dense highlighting maps.
- Expose explicit UTF-8 byte ranges and allocation-free rune iteration on text
  snapshots while keeping rune-based editing ranges.
- Pack MonoText viewport rows into UTF-8 buffers and interned styles, and stream
  Moe and terminal rows into the viewport without full temporary cell grids.
  Grid replacement and scrolling now take row providers instead of owned cell
  arrays.
- Share immutable FigDraw glyph layouts with per-line range views, retain only
  one copy of aliased source/display UTF-8, and omit duplicate geometry arrays
  from frozen layouts. Large TextViews draw visible lines through the viewport.
