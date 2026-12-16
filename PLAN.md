# Merenda work plan

Start with lifecycle failures and long-running Kosmo sessions. Use measured
workloads to prioritize memory and layout changes. The remaining sections
cover application features, experiments and optional refactors.

Keep open work here. Record shipped behavior in the [guides](docs/design.md)
and [changelog](CHANGES.md), and measurements in [benchmarks](docs/benchmarks/).

## Lifecycle and platform reliability

- [ ] **Idle Kosmo sessions.** Reproduce the [idle session test](tests/kosmo/lifetimes.nim)
  on macOS with Nim 2.4.4. On 2026-12-16 it failed both on `43468b33` and
  after the agent-session rebase. The application, manager, window and content
  references survived close and reopen. Check standard-menu targets and native
  dispatch captures with a windowless application under ARC. Preserve menu
  commands between windows and verify native and in-window dispatch.
- [ ] **Long sessions.** Extend the [resource lifetime checks](tests/integrations/resourcelifetimes.nim)
  with multiple windows, terminals, Git refreshes, Markdown and editor tabs.
  Capture descriptor types and the failing allocation for the 0.24.0
  “Too many open files” report. The bounded runs have not reproduced it.
  Compare children, owned workers, descriptors and memory after warmup.
- [ ] **Native close.** Verify that Siwin's Windows and X11 OS-close paths wait
  for GPU completion and renderer destruction before native teardown. Cover
  repeated close and runtime shutdown. See [shutdown ownership](docs/reliability.md#renderer-shutdown-ownership).
- [ ] **macOS activation.** Reproduce the local window order and foreground
  failures in [native window activation](tests/integrations/nativewindowactivation.nim).
  Check modal windows and context menus. Commit `52a84ee9` also failed locally
  while CI run `36279008824` passed. Keep the ordering assertions intact.
- [ ] **Linux watches.** Exercise dmon on newly created nested directories,
  multiple windows, missed events and shutdown before removing forced polling.
- [ ] **Animation workers.** Preserve dispatcher reuse and the [descriptor
  regression](tests/nimkit/animations.nim). Before changing Chronos teardown
  in Sigils, audit timers, signals, channels, locks and thread ownership.
  Exercise shared clocks stopping in either order and immediate shutdown on
  Linux and macOS under ARC and ORC.

## Kosmo sessions and readers

- [ ] Verify [Codex and Claude Code hooks](docs/agent-sessions.md#optional-live-status)
  with both clients. Open Kosmo mid-turn and simulate missed permission,
  stop and interrupt events. Compare **Working** and **Needs input** with
  Codex transcript events and verify that stale status clears.
- [ ] Investigate the intermittent macOS Nim 2.2.12 timeout in
  `Kosmo Git diff::summary and expanded files share wheel scrolling`.
  Capture repository, patch, highlight, Markdown and layout work pending at
  the first `waitForDiff()`. Keep its deadline. Nine retries and a full Kosmo
  run passed after a rebuild without a behavior change.

## Memory and responsiveness

Use the [reliability guide](docs/reliability.md), [text measurements](docs/benchmarks/text-memory.md)
and [workspace probe](tests/benchmark_memory.nim). Measure live bytes, peak
overlap, allocation traffic and process RSS separately. Record workload,
revision, backend and timing endpoints.

- [ ] **Workspace budgets.** Measure images, downloads, Markdown previews,
  embedded views, Git diffs and long chat histories together. Account for
  in-flight workers and renderer replicas. Set aggregate budgets, then test
  eviction, release on close and recovery on reopen.
- [ ] **Terminal search.** Stream rows from scrollback and bound the match
  index. Preserve literal and regex matches across wraps, newlines, wide and
  combining cells, case conversion, eviction and reset.
- [ ] **Highlighting.** Measure Matter source extraction during edit bursts.
  Compare versioned immutable sources with changed lines and lexical
  checkpoints. Budget queued and in-flight bytes across editors while
  preserving cancellation, fallback colors and completion.
- [ ] **Git diff.** Share immutable patches by file and revision across
  snapshots, sections and highlighting. Keep distinct visible and full-context
  patches where necessary. Count styles and layouts alongside existing limits.
- [ ] **Moe adapter.** Measure suffix movement when a replacement changes the
  segment count. Replacing seven segments per row with one took about 131 ms
  for 32k rows and 496 ms for 64k. Record any required Moe changes here for
  separate review. Do not modify Moe or open a Moe PR for this work.
- [ ] **Text layout.** Profile width-only reflows, gap edits and scrolling
  with [fragments](tests/benchmark_render_fragments.nim) and
  [snapshots](tests/benchmark_render_snapshots.nim). Check both font backends
  and partial fallback. Revisit source reuse only with a measured benefit.
  Preserve request coalescing and generation checks. Viewport-only layout
  needs height estimation, navigation, selection and offscreen invalidation.
- [ ] **Editing.** Extend attributed undo deltas to safe cases, coalesce typing
  and composition, and budget history bytes. Compare shared chunks or a piece
  table with gap storage for large edits and replay. Preserve delegate,
  grouping, marked-text and [checkpoint semantics](docs/undo-history.md).
- [ ] **Syntax spans.** Extend SynEdit's incremental path to multiline state
  and custom highlighters. Evaluate borrowed Markdown highlights and a byte
  callback only where ownership and conversion costs justify them. Keep rune
  ranges public and reject offsets inside a multibyte rune.

## Layout and interaction

### Solver limits

NimKit already budgets solves, partitions independent groups and retries
after input changes. See the [constraint tests](tests/nimkit/constraints.nim)
and [persistent layout experiment](docs/benchmarks/persistent-layout/README.md).

- [ ] Profile oversized graphs and dense substitutions. The original stall
  involved about 31,858 views and 249,000 rows or constraints. Check work
  inside pivots and coefficient merges, including a single slow insertion.
  Exercise tiny deterministic budgets, atomic frame publication, diagnostics
  and suppression of unchanged failures.
- [ ] Compare selective geometry stays and generated inputs against fresh
  solves. Check cross-container constraints, hidden views and fitting.
  Measure retained solver overhead, invalidation, priority ties and fallback
  before widening [persistent layout](docs/layout-measurement.md#experimental-persistent-solver).
- [ ] If profiling still points to KiwiBerry, evaluate reverse row indexes
  and bulk merges of sorted coefficients. Seek approval before editing a dependency.

### DirectView

- [ ] Validate an editable shipping screen beyond [Kosmo About](src/merenda/kosmo/about.nim).
  Check Apply as one undoable change, Cancel, conflicting external edits,
  save recovery and stale callbacks after reopening. Exercise keyboard focus,
  accessibility and [IME composition](tests/integrations/nativecomposition.nim)
  across hiding and switching windows.
- [ ] Repeat scrolling, editing and teardown with [buffered rows](tests/nimkit/directcollectiondemo.nim).
  Measure mounted views, subscriptions, collection publication copies and
  p50/p95 input-to-presentation latency. Compare the [buffered fixture](docs/benchmarks/intrinsic-buffered/README.md).
  Publish platform and revision details before stabilizing the [API](docs/declarative-direct-views.md).

### Declarative dragging

- [ ] Profile preparation, movement and settlement in the [discrete drag implementation](docs/declarative-dragging.md).
  Test variable heights, nested stacks, failed candidate solves and stale
  revisions. Compare detached geometry with the committed result. Budget the
  whole gesture, cap cached previews and evaluate the final pointer position.
- [ ] Add autoscroll, keyboard equivalents, announcements and reduced motion.
  Refresh or cancel on viewport, scale, font and appearance changes. Validate
  virtualized target geometry without mounting every row.
- [ ] Explore explicit creation and deletion targets, chaining and interpolation.
  Start with two endpoints, ties and degenerate cases before 2D interpolation.
  Keep previews separate from the model and commit one undoable transition.
- [ ] For continuous controls, test bounded geometry-only optimization with
  warm starts, explicit constraints and scaling. Reject non-finite or infeasible
  results. Keep the last feasible state or cancel on exhaustion. Preserve
  [Dragology attribution](docs/licenses/dragology.txt).

## Tekton authoring

Build on the [authoring workflow and measurements](docs/tekton-review.md).

- [ ] Edit controller and menu trees, localization strings, bindings and theme rules.
- [ ] Add visual reparenting, anchor handles, multi-selection, alignment and snapping.
- [ ] Extend the palette to model-backed controls with serialization contracts.
  Wire controllers, actions and outlets across a multi-window document.
- [ ] Attach to a running application and track external changes, including
  custom types, without losing history or live object identity.
- [ ] Diagnose ambiguous layouts and attribute conflicts to generated inputs.
  Measure complex layouts, assets and native rendering.

## Optional refactors

- [ ] Share remaining Button and ButtonCell choice painting while preserving
  hover, focus, matrix state, editor behavior and icon placement.
- [ ] Share editor and pane command execution while keeping focused-group
  routing, selection, read-only Markdown and document-specific saves intact.
- [ ] Share shortcut JSON validation and atomic loading. Keep platform parsing,
  duplicate policies, prefix checks, diagnostics and disabled bindings distinct.
- [ ] Share date and time popup lifecycle, accessibility and focus restoration.
  Preserve immediate date selection and draft-based time controls. Test stale
  dismissals, failed opens and presentation changes.

## Validation

Run the relevant shared runner and `atlas-run tests` for code changes. Compile
examples with `atlas-run tests --compile-only examples/all_compile.nim`.
Use the [ownership sanitizer checks](docs/reliability.md#ownership-sanitizers)
for lifetime changes. Document platform gaps and keep unresolved tests enabled.
