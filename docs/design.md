# NimKit Design

This document summarizes the architecture that is already in place for
Merenda's pure Nim UI layer. It keeps the completed work in a stable design
form, while the [work plan](../PLAN.md) tracks what still needs to be done.

For detailed layout input, invalidation, cache, and solver design, see
[`docs/layout.md`](layout.md).

## Design Goals

- Keep the public API Nim-native: value objects for data, `ref object` for
  identity-bearing UI objects, and proc/template convenience APIs where they
  make call sites clearer.
- Keep backend/runtime details private. Public NimKit APIs should expose Nim
  values and NimKit objects, not renderer, native-window, or foreign-runtime
  implementation details.
- Use selector-backed hooks where dynamic dispatch is useful: events, drawing,
  layout, actions, delegates, data sources, and responder commands.
- Keep ordinary widget state as plain fields behind mutation procs. Use `Sigil`
  as a signal bus or for genuinely observed state, not as default storage for
  frame, title, enabled, highlighted, text, or scalar control flags.
- Resolve visual metrics through `Theme`, inherited `Appearance`,
  `StyleContext`, typed style keys, tokens, and concrete style objects.
  Controls should consume resolved styles rather than inspect token names.

## Core Objects

NimKit currently covers the desktop-control foundation:

- `Application`, `Window`, `Responder`, and `View`
- `StackView`, `FormView`, and `GridView`
- `Control`, `Cell`, `ActionCell`, `Button`, checkbox/radio variants
- `TextField`, `ComboBox`, `PopupListView`, and `TableView`

Geometry, events, key identifiers, modifiers, popup options, control state, and
layout directions are plain Nim value types. `chroma.Color` is used directly
for color state because it is already the rendering/data interchange type.

Identity-bearing GUI objects are `ref object`s: applications, windows, views,
controls, widgets, responders, native handles, and target/action objects.

## Views And Responders

`View` owns the common geometry and lifecycle surface:

- frame/bounds geometry
- hierarchy and lifecycle hooks
- optional clipping
- coordinate conversion
- hit testing
- dirty-rect invalidation
- `needsLayout` and constraint-update lifecycle flags
- style identity and inherited appearance
- layout priorities, constraints, and generated layout state

`Responder` provides next-responder links, selector forwarding, first-responder
hooks, command fallback behavior, and key-view traversal support.

Responder event handlers return `bool`: `true` means the event or action was
consumed, while `false` lets dispatch continue to `nextResponder`. Windows use
the same contract for key down/up, modifier changes, mouse button and tracking
events, help/cursor events, scroll-wheel delivery, key equivalents, command
selectors, valid-requestor lookup, and undo-manager lookup. Controls may apply
their own policy before forwarding, so generic responder dispatch stays separate
from widget-specific interpretation.

`Window` owns content, first-responder state, hover/active/focus-visible state,
key bindings, key-view loops, scale-aware coordinate conversion, mouse capture
during drag/up tracking, repeated click counts, scroll bubbling, popup
presentation, render flushing, and native window integration.

## Theme And Rendering

The theme system is the single source of drawing and measurement metrics:

- `Theme` stores typed style tokens and style rules.
- `Appearance` provides inherited theme resolution.
- `StyleContext` carries role, state, id, and classes.
- Concrete style values such as `ButtonStyle`, `ChoiceButtonStyle`,
  `TextFieldStyle`, `ComboBoxStyle`, `TableViewStyle`, and `RowItemStyle` are
  what rendering and measurement consume.

The default theme uses an Aqua-like control language with gradients, shadows,
focus rings, borders, corner radii, indicator metrics, arrow metrics, and
control text insets expressed through the common style system.

Rendering is FigDraw-based and selector-driven:

- `DrawContext` handles FigDraw node insertion, text layout, local-to-window
  geometry conversion, focus rings, shadows, and shared control drawing helpers.
- `rendering.nim` performs generic view traversal, display preparation/cleanup,
  appearance propagation, and per-widget draw selector dispatch.
- Built-in controls draw on the widget/cell side. Rendering traversal stays
  generic rather than growing control-specific branches.
- `buildRenders` keeps render construction testable without a live native
  window.

The application event loop drains native events and queued application work
without requesting a redraw merely because the loop woke up. View display or
layout invalidation requests a render for the affected window. Siwin also
requests `onRender` for native surface damage, including X11 `Expose` and
same-size WinAPI `WM_PAINT` damage; those backend handlers must schedule renders
before Merenda can rely on this contract.

An `onRender` callback is honored even when the view tree is clean: the native
surface may need its existing content presented again. Clean view contributions
reuse their cached render fragments. Unhandled events and worker notifications
that leave the UI unchanged do not request a frame.

Scrolling updates the ancestor content transform. Descendant transforms stay
cached unless their own placement changes; explicit drawing layers retain their
absolute layer placement. A drawing slot that reads `DrawContext.bounds()` or
`visibleRect()` is recaptured when that geometry changes. Read these values
inside the slot that uses them, or include derived geometry in that slot's
revision (as MonoText does for the visible column range). Renderer updates omit
unchanged view ordering as well as unchanged drawing and placement payloads.

## Intrinsic Sizing

NimKit follows the Cocoa-style split where controls ask cells and resolved
style metrics for natural sizes:

- Plain `View` defaults to no intrinsic metric.
- `Control.sizeToFit` asks the installed cell for its measured size.
- Cell measurement owns control content sizing for button titles, checkbox and
  radio indicators, text-field text/editor chrome, and combo-box selected text
  plus arrow/list metrics.
- `intrinsicContentSize`, `invalidateIntrinsicContentSize`, `sizeThatFits`,
  and `sizeToFit` are distinct API concepts.
- Property changes invalidate intrinsic size and parent layout lazily; ordinary
  content changes do not resize frames immediately.
- Content hugging and compression resistance priorities are stored per axis and
  contribute to generated solver inputs when a view participates in layout.

Measurement and rendering use the same resolved style values so text/chrome
rectangles agree in tests and examples.

## Constraints And Layout

The layout core is Cocoa-like at the public edge and more direct internally:

- `View` has a constraint update lifecycle:
  `needsUpdateConstraints`, `setNeedsUpdateConstraints`, `updateConstraints`,
  and `updateConstraintsForSubtreeIfNeeded`.
- `LayoutConstraint` stores authored constraints as
  `first.attr relation second.attr * multiplier + constant`, with priority,
  active state, and owner storage.
- Typed anchors, content layout guides, edge-pinning helpers, property-style
  constraint mutation, and varargs activation/storage helpers sit on top of
  that model.
- Common edge-pinning helpers activate constraints by default. Inactive
  builders remain available for delayed activation.
- Kiwiberry/Cassowary solves active constraints per view subtree after
  constraint updates and before layout hooks.
- The solver keeps the subtree root fixed, preserves descendant geometry with
  edit-variable stays, scopes variables to the collected subtree, supports
  sibling constraints, and honors stronger soft priorities.
- Intrinsic sizes generate compression and hugging inequalities for opted-in
  or constraint-participating views.

Autoresizing masks are a compatibility path rather than normal authored
constraints. `AutoresizingState` stores reference geometry and separates local
reference refresh from generated input rebuilds, so superview geometry changes
can rebuild equations without replacing the stored reference too early.

Generated layout inputs are source-tagged, cached by source, and exposed
through summaries such as `generatedLayoutSummary` and
`constraintsAffectingLayout` rather than mixed into `view.constraints()`.

## Layout Invalidation

The layout invalidation bus is the core primitive for cache and lifecycle
dirtying:

- Setters emit `layoutInputChanged(view, reason)` when a mutation affects
  constraints, intrinsic size, generated inputs, or layout.
- The layout slot maps reasons to local dirty sources, aggregate dirty sources,
  lifecycle flags, and autoresizing state.
- Superview geometry changes use a separate `geometryDidChange` bus. Children
  subscribe to their current superview and translate that signal to
  `lirSuperviewGeometry`, so moved children stop receiving old-parent geometry
  dirties.
- The generated input cache can rebuild per-source buckets where practical.
- First solve, user-constraint changes, and structural changes still rebuild
  all generated buckets for correctness.

Display invalidation remains separate from layout-input invalidation.

## Containers

Simple containers stay native instead of forcing every layout through solver
constraints:

- `StackView` owns arranged subviews, orientation, spacing, edge insets,
  cross-axis alignment, fill/fill-equally distribution, intrinsic measurement,
  priority-guided growth/shrink, hidden-view omission, and lifecycle-driven
  layout.
- `FormView` owns label/field rows, max label-column measurement,
  field-column stretching, row/column spacing, edge insets, label/row
  alignment, minimum field width, hidden row omission, intrinsic measurement,
  and lifecycle-driven layout.
- `GridView` owns explicit row/column placement, row/column spacing, edge
  insets, directional cell alignment, spanning items, hidden-view omission,
  intrinsic measurement, and lifecycle-driven layout.

Containers can participate in external constraints through intrinsic size and
the same view lifecycle, but they do not need to express their internal
row/column allocation as public constraints.

## Controls And Widgets

Controls are kept thin and cell-driven:

Action targets on controls, action cells, menu items, and their item models are
non-owning and use zeroing responder references. The application must keep an
ordinary target alive. Once it is released, the target becomes nil and normal
nil-target responder-chain routing applies. Assigning a non-nil `DynamicAgent`
that is not a `Responder` raises `ValueError`.

`newActionTarget(action, receiver, handler)` creates an `ActionAdapter` that holds
a zeroing reference to its receiver and a non-capturing `.nimcall.` handler.
The factory marks inline `do` blocks `.nimcall.` before type checking their body;
captured variables are rejected. Named handlers must also use `.nimcall.`. The handler takes
`(receiver, sender)` and safely does nothing after the receiver
is released. For example:

```nim
button.target = newActionTarget(change, controller) do(
  controller: MyController, sender: DynamicAgent
):
  controller.applyChange()
```

The two-argument `newActionTarget(action, callback)` remains available for
compatibility and creates a `ClosureTarget`. Assigning a value whose static type
is `ActionAdapter` or `ClosureTarget` through `target=` (or `setTarget` on an
action cell) retains it until replacement. If converted to `Responder` or `DynamicAgent`,
assignment is non-owning instead; keep another owner in that case. A retained
closure must not strongly capture its owning control or menu item, or it can form
a cycle. Menu and matrix models preserve explicitly retained callback targets
when they are copied or rebuilt. Models with targets must remain on their owning
UI thread; a zeroing reference does not make responder access thread-safe.
Use `initMenuItemModel` or `initMatrixItemModel` and their `target=` setters to
configure model targets; the former public object-constructor field is no longer
available.

The shared `ActionTarget` value stores either a zeroing responder reference or an
owned receiver. Retained callback targets do not need a second, weak registration.
The action-cell `setRetainedTarget` API remains an explicit ownership choice for
other responder adapters. Copies preserve the selected ownership policy and
receiver identity. Kosmo settings use explicit-receiver adapters; SearchBar
buttons use named actions on their owning bar. Neither form captures its owner.
Nimdex settings use a zeroing delegate link for action and status requests. The
application owns this delegate, which in turn holds zeroing links to its editor
controller and window manager. Settings callers provide `nimdexDelegate` instead
of the former `nimdexAction` and `nimdexStatus` closure arguments.

- `Cell` and `ActionCell` store control-view back references, enabled and
  highlighted state, button state cycling, and target/action storage.
- `Control` owns cell installation, cell selector forwarding, enabled state,
  target/action, and closure-backed action targets.
- `Button` owns title, state cycling, mixed-state support, checkbox/radio
  variants, highlight/tracking behavior, keyboard activation, and release
  outside cancellation.
- `TextField` owns string value, alignment, text color, editable/selectable
  flags, selected range/insertion state, delegate hooks, first-responder
  editing state, and default text editing command handlers.
- `ComboBox` owns local item storage through `ComboBoxCell`,
  selector-backed data source/delegate hooks, popup presentation preference,
  popup open policy, selected string/index syncing, and text selector
  compatibility.

Popup and list behavior shares a narrow base:

- `ScrollView` owns a `ClipView`, optional axis scrollers, and a document view.
  Scrollers are real child views: they draw their track/knob, page on gutter
  clicks, and drag the knob by translating track position into content offset.
- Clip-view scroll position is represented by bounds origin. Core frame and
  layout-frame updates preserve existing bounds origins while updating bounds
  sizes, so scroll offsets survive normal layout passes.
- `RowViewport` stores visible-row window state and common row geometry.
- `PopupListView` handles transient single-column popup drawing, row tracking,
  scrolling, highlighting, activation, and close callbacks.
- `Window` owns a transient popup/session layer with owner responder,
  optional transient window, dismissal reason, callback, and focus restoration.
- `TableView` owns the public row control surface. It supports selector-backed
  row count/value data sources, delegate notifications for selection,
  activation, visible-row drawing, row enabled policy, and row selectability
  policy, none/single/multiple/extended selection, Shift range extension,
  command/control discontiguous toggles, keyboard and mouse navigation, wheel
  scrolling, intrinsic sizing, target/action activation, dedicated
  `srTableView` and `srRowItem` theme roles, and shared `RowState` row
  rendering.
- `TableContentView` is the internal row document for `TableView`. It stays
  non-focusable and manually tiled by the table, keeping selection and keyboard
  behavior on `TableView` while providing a concrete scroll-hosted content-view
  boundary.
- `TableView` virtualizes rows as private reusable row views under
  `TableContentView`. Row views hold plain `RowState` values, draw through
  the shared row renderer, do not participate in hit testing or focus, and are
  retargeted from the clip-view visible rect as scrolling or resizing changes
  the visible window.
- `drawRow` receives row-local drawing bounds plus `RowState`. Callers that
  want stock styling with small additions can call `drawTableRowItem(tableView,
  context, rect, row)` from inside the delegate hook.
- `rowIsEnabled` feeds `RowState.enabled`, while `shouldSelectRow`
  controls whether mouse, keyboard, and programmatic selection can include a
  row. Disabled rows are also treated as nonselectable.

The transient session layer is intentionally smaller than a full AppKit modal
system. It gives menus, popovers, combo boxes, and future drag/tracking flows a
common dismissal/focus base without committing to full modal behavior too early.

## Item Models And Controllers

`TableModel` and `ArrayController` own a common private `ItemCollection[T]` value
state. It stores typed source items, a reusable visible source-index projection,
and one lazy identity table containing both source and arranged positions.
Count and item queries do not build identity indexes. Arranged identity queries
index only visible items; source positions are filled only for a source lookup.
Per-entry generations reject stale arranged positions without scanning hidden
identities on every refresh. Once built, source positions are updated during
append, insert, delete, and move operations; arrangement
refreshes update visible positions only when an identity query needs them.
Duplicate identifiers retain their first source and first visible occurrences.
Partial identity tables retain existing keys across insertions and moves and
remove deleted keys; full source tables also update source positions.
Replacing the source releases the identity table. Mutations invalidate the
arrangement before controller notifications are emitted. Queries reuse it until
source data, filtering, or sorting changes; reassign the filter when external
state captured by its predicate changes.

The models name this shared storage `xRows` and `xItems`. Source access uses
`len`, `[]`, and the borrowed `items`/`pairs` iterators. The collection's `len`
counts all source items; model/controller `len` counts the visible arrangement.
Field assignment uses `collection[sourceIndex, key] = value`, preserving the
item's mutation behavior and invalidating the arrangement.

Each owner supplies an `arrangedItems` iterator that refreshes the arrangement
before borrowing items in display order. Traversal callers never prepare the
cache themselves. The shared storage keeps its index sequence for sorting and
random access. `arrangedRows` reserves its returned sequence using the known
visible count before copying rows into it.

The public models retain their row/item types, lookup errors, column metadata,
comparison policies, and formatting/parsing adapters. Controller identity,
selection, and observation stay above the shared storage layer. Comparison
callbacks are used synchronously and are never retained by the collection state.

A small private template shares the cached-arrangement guard and dispatches
sorted rebuilds to separate helpers, so count/item queries and unsorted refreshes
do not allocate comparator closures. Arrangement rebuilding reuses its buffer
and leaves it invalid if a predicate or comparator raises, so the next query
retries. Model field projections borrow ObjectValue fields and reuse their typed
optional accessors for defaults.
Widget-specific data-source protocols, selection, and view lifecycles remain in
their existing modules.

## Native Integration

NimKit uses siwin-backed native windows and FigDraw renderers internally:

- popup presentation can be automatic, native-window-backed, or inline
- input conversion is native-scale-aware
- run-loop helpers support frame-limited tests
- native handles and renderers remain behind diagnostics/test escape hatches

Public rendering tests can construct FigDraw render trees without opening a
native window, while application tests still cover native pumping.

## Module Guide

- `nimkit.nim`: public API aggregator.
- `types.nim`: geometry, colors, events, key/modifier enums, control enums,
  popup options, layout directions, and related value types.
- `selectors.nim`: typed selectors for actions, drawing, events, text editing,
  key-view commands, combo-box hooks, and layout hooks.
- `responders.nim`: responder chain and command fallback.
- `drawing.nim`: `DrawContext`, FigDraw insertion, text layout, geometry
  helpers, focus rings, shadows, and shared drawing helpers.
- `keybindings.nim`: platform key binding profiles and selector mappings.
- `viewbase.nim`, `viewgeometry.nim`, `viewprotos.nim`, `views.nim`: view
  storage, geometry helpers, lifecycle protocols, and view behavior.
- `viewconstraints.nim`: constraints, anchors, guides, solver integration,
  generated layout inputs, and layout debugging summaries.
- `stackviews.nim`, `formviews.nim`, `gridviews.nim`: native layout
  containers.
- `cells.nim`, `controls.nim`, `buttons.nim`, `textfields.nim`,
  `comboboxes.nim`: controls, cells, and popups.
- `tables/`: table value types, model adapters, selection, cells, presentation,
  persistence, input, and dragging. `tables/tableviews.nim` constructs the widget
  and exports its public APIs.
- `theme.nim`: style keys, tokens, rules, appearances, resolved styles,
  insets, shadows, metrics, and default themes.
- `rendering.nim`: generic render traversal and render-tree construction.
- `backend.nim`, `windows.nim`, `application.nim`: native backend, window
  behavior, and application lifetime.

## Examples And Tests

Runnable examples cover hello/button demos, button counter, checkbox/radio,
text field, combo box, combo scroll, list view, controls showcase, layout
showcase, and grid preferences.

Focused tests cover value types, views, layout containers, controls, text
fields, combo boxes, list views, responders, key bindings, rendering,
screenshots, and native application pumping.
