import sigils/core
import sigils/selectors

import ../core/events
import ../core/selectors as nimkitSelectors
import ../view/views

type
  ViewSelectionHandler* = proc(view: View, event: MouseEvent) {.closure.}
  ViewSelectionRemovalHandler* = proc(view: View) {.closure.}

  ViewSelectionOptions* = object
    includeRoot*: bool
    consumeUnhandledClicks*: bool
    followsSubviewChanges*: bool

  ViewSelectionState = ref object of Agent
    root: View
    handler: ViewSelectionHandler
    removalHandler: ViewSelectionRemovalHandler
    options: ViewSelectionOptions
    tokens: seq[tuple[view: View, token: SwizzleToken]]
    observedViews: seq[View]
    installed: bool

  ViewSelectionOwner = object
    state: ViewSelectionState

  ViewSelection* = object
    ## Copies share the installation. Dropping the last handle removes the hooks.
    owner: ref ViewSelectionOwner

proc uninstallState(state: ViewSelectionState): bool {.raises: [].}

proc `=destroy`(owner: ViewSelectionOwner) {.raises: [].} =
  discard owner.state.uninstallState()
  `=destroy`(owner.state)

proc state(selection: ViewSelection): ViewSelectionState =
  if not selection.owner.isNil:
    result = selection.owner.state

proc installOnSubtree(state: ViewSelectionState, view: View, includeSelf: bool)
proc uninstallFromSubtree(state: ViewSelectionState, view: View)

protocol ViewSelectionLifecycleSlots of ViewLifecycleProtocol:
  proc didAddSubview(state: ViewSelectionState, child: View) {.slot.} =
    state.installOnSubtree(child, includeSelf = true)

  proc willRemoveSubview(state: ViewSelectionState, child: View) {.slot.} =
    let onRemoval = state.removalHandler
    if not onRemoval.isNil:
      onRemoval(child)
    state.uninstallFromSubtree(child)

func initViewSelectionOptions*(
    includeRoot = true, consumeUnhandledClicks = true, followsSubviewChanges = true
): ViewSelectionOptions =
  ViewSelectionOptions(
    includeRoot: includeRoot,
    consumeUnhandledClicks: consumeUnhandledClicks,
    followsSubviewChanges: followsSubviewChanges,
  )

proc root*(selection: ViewSelection): View =
  if selection.state.isNil: nil else: selection.state.root

proc installed*(selection: ViewSelection): bool =
  not selection.state.isNil and selection.state.installed

proc hasMouseHook(state: ViewSelectionState, view: View): bool =
  for entry in state.tokens:
    if entry.view == view:
      return true

proc observesView(state: ViewSelectionState, view: View): bool =
  for observed in state.observedViews:
    if observed == view:
      return true

proc observeView(state: ViewSelectionState, view: View) =
  if view.isNil or not state.options.followsSubviewChanges or state.observesView(view):
    return
  state.observeProtocol(view, ViewSelectionLifecycleSlots)
  state.observedViews.add view

proc installMouseHook(state: ViewSelectionState, view: View) =
  if view.isNil or state.hasMouseHook(view):
    return

  let
    selectionState = state
    wrapper: AroundMethod = proc(
        self: DynamicAgent, invocation: var Invocation, next: DynamicMethod
    ) =
      var originalConsumed = false
      if not next.isNil:
        next(self, invocation)
        if invocation.handled:
          originalConsumed = invocation.resultAs(bool)

      let event = invocation.argsAs(MouseEvent)
      if event.button != mbPrimary:
        return

      if not selectionState.installed:
        return
      # A callback may uninstall the selection while it is running.
      let handler = selectionState.handler
      if not handler.isNil:
        handler(View(self), event)

      if selectionState.options.consumeUnhandledClicks and not originalConsumed:
        invocation.setResult(true)

  state.tokens.add (
    view: view,
    token: DynamicAgent(view).pushMethod(nimkitSelectors.mouseDown(), wrapper),
  )

proc installOnSubtree(state: ViewSelectionState, view: View, includeSelf: bool) =
  if view.isNil or not state.installed:
    return
  state.observeView(view)
  if includeSelf:
    state.installMouseHook(view)
  for child in view.subviews:
    state.installOnSubtree(child, includeSelf = true)

proc uninstallFromSubtree(state: ViewSelectionState, view: View) =
  if view.isNil:
    return

  for idx in countdown(state.observedViews.high, 0):
    let observed = state.observedViews[idx]
    if view.containsView(observed):
      state.unobserveProtocol(observed, ViewSelectionLifecycleSlots)
      state.observedViews.delete(idx)

  for idx in countdown(state.tokens.high, 0):
    if view.containsView(state.tokens[idx].view):
      discard state.tokens[idx].token.popMethod()
      state.tokens.delete(idx)

proc uninstallState(state: ViewSelectionState): bool =
  if state.isNil or not state.installed:
    return

  state.installed = false
  for idx in countdown(state.observedViews.high, 0):
    state.unobserveProtocol(state.observedViews[idx], ViewSelectionLifecycleSlots)
  state.observedViews.setLen(0)

  for idx in countdown(state.tokens.high, 0):
    result = state.tokens[idx].token.popMethod() or result
  state.tokens.setLen(0)
  state.root = nil
  state.handler = nil
  state.removalHandler = nil

proc installViewSelection*(
    root: View,
    handler: ViewSelectionHandler,
    options = initViewSelectionOptions(),
    removalHandler: ViewSelectionRemovalHandler = nil,
): ViewSelection =
  if root.isNil:
    return

  let state = ViewSelectionState(
    root: root,
    handler: handler,
    removalHandler: removalHandler,
    options: options,
    installed: true,
  )
  new(result.owner)
  result.owner.state = state
  state.installOnSubtree(root, options.includeRoot)

proc uninstall*(selection: var ViewSelection): bool {.discardable.} =
  result = selection.state.uninstallState()
  selection.owner = nil
