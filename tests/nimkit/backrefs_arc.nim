## ARC back-reference behavior shared by the NimKit test runner.
import std/[times, unittest]

import sigils/core

import merenda/foundation/backrefs
import merenda/nimkit
import merenda/nimkit/responder/responders as nimkitResponders
import merenda/nimkit/view/[viewbase, viewconstraints]

static:
  doAssert compileOption("mm", "arc") or compileOption("mm", "orc") or
    compileOption("mm", "atomicArc")

type
  IntrinsicLifetimeView = ref object of View
  WindowLifetimeAnimation = ref object of Animation
    window: Window

  PopupCloseDelegate = ref object of Responder
    popup: Window
    closes: int

  RegistryOwner = ref object
    first, second: BackRefSet[RegistryOwner]

  ActionReceiver = ref object of Responder
    calls: int
    callback: proc(enabled: bool) {.closure.}

proc enabled(receiver: ActionReceiver): bool =
  receiver.calls > 0

proc actionWithShadowedGetter(receiver: ActionReceiver, enabled: bool): ActionAdapter =
  newActionTarget(actionSelector("test.shadowedGetter"), receiver) do(
    receiver: ActionReceiver, sender: DynamicAgent
  ):
    if not receiver.callback.isNil:
      receiver.callback(receiver.enabled())

static:
  doAssert not compiles(
    block:
      proc withCapture(receiver: Responder) =
        var calls = 0
        let handler = proc(receiver: Responder, sender: DynamicAgent) {.closure.} =
          inc calls
        discard newActionTarget(actionSelector("test.rejectCapture"), receiver, handler)

      withCapture(newResponder())
  )
  doAssert not compiles(
    block:
      proc withContextCapture(receiver: Responder) =
        var calls = 0
        let handler = proc(
            receiver: Responder, context: int, sender: DynamicAgent
        ) {.closure.} =
          calls += context
        discard newActionTarget(
          actionSelector("test.rejectContextCapture"), receiver, 1, handler
        )

      withContextCapture(newResponder())
  )

protocol IntrinsicLifetimeLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(view: IntrinsicLifetimeView): IntrinsicSize =
    initIntrinsicSize(120, 30)

protocol PopupCloseDelegateHooks of PopupWindowDelegateProtocol:
  method popupWindowDidClose(delegate: PopupCloseDelegate, window: Window) =
    check window == delegate.popup
    check window.isClosed
    inc delegate.closes

proc newIntrinsicLifetimeView(): IntrinsicLifetimeView =
  result = IntrinsicLifetimeView()
  initViewFields(result, rect(0, 0, 120, 30))
  result.autoresizingMaskConstraints = false
  discard result.withProtocol(IntrinsicLifetimeLayout)

proc observe(view: View): BackRef[View] =
  result.target = view

proc closeAfterAnimation(window: Window) {.slot.} =
  window.close()

suite "NimKit ARC back references":
  test "receiver actions can call getters shadowed in the creating scope":
    let receiver = ActionReceiver(calls: 1)
    initResponder(receiver)
    var observed = false
    receiver.callback = proc(enabled: bool) =
      observed = enabled
    let button = newButton("Run")
    button.target = actionWithShadowedGetter(receiver, false)
    button.action = actionSelector("test.shadowedGetter")
    check button.sendAction()
    check observed

  test "action adapters copy explicit context and release their receiver":
    let button = newButton("Run")
    let action = actionSelector("test.contextReceiver")
    var observed: BackRef[ActionReceiver]
    block:
      let receiver = ActionReceiver()
      initResponder(receiver)
      observed.target = receiver
      var amount = 3
      button.target = newActionTarget(
        action,
        receiver,
        context = amount,
        handler = proc(receiver: ActionReceiver, context: int, sender: DynamicAgent) =
          check sender of Button
          receiver.calls += context,
      )
      amount = 8
      button.action = action
      check button.sendAction()
      check receiver.calls == 3
    check observed.isNil
    check button.sendAction()

  test "action adapters accept a nil pointer context":
    let receiver = ActionReceiver()
    initResponder(receiver)
    let adapter = newActionTarget(
      actionSelector("test.nilContext"),
      receiver,
      pointer(nil),
      proc(receiver: ActionReceiver, context: pointer, sender: DynamicAgent) =
        discard,
    )
    check not adapter.isNil

  test "non-capturing action adapters do not retain their receiver":
    let button = newButton("Run")
    var observed: BackRef[ActionReceiver]
    block:
      let receiver = ActionReceiver()
      initResponder(receiver)
      observed{} = receiver
      let action = actionSelector("test.explicitReceiver")
      button.target = newActionTarget(action, receiver) do(
        receiver: ActionReceiver, sender: DynamicAgent
      ):
        check sender of Button
        inc receiver.calls
      button.action = action
      check button.sendAction()
      check receiver.calls == 1
    check observed.isNil
    check button.target() of ActionAdapter
    check not (button.target() of ClosureTarget)
    check button.sendAction()
    button.target = nil
    check button.target().isNil

  test "action target copies retain callbacks and switch ownership independently":
    var storage, copied: ActionTarget
    var observed: BackRef[Responder]
    block:
      let callback = newActionTarget(actionSelector("test.sharedStorage")) do(
        sender: DynamicAgent
      ):
        discard sender
      observed{} = Responder(callback)
      storage{} = callback
      copied = storage
    check not observed.isNil
    expect ValueError:
      storage{} = DynamicAgent()
    check storage{} == observed{}
    storage{} = Responder(nil)
    check storage{}.isNil
    check copied{} == observed{}
    copied{} = nil
    check observed.isNil

  test "dereferencing returns the target or nil after it is released":
    var reference: BackRef[View]
    var retained: View
    check reference{}.isNil
    block:
      let view = newView()
      reference{} = view
      check reference{} == view
      retained = reference{}
      check retained == view
    check reference{} == retained
    retained = nil
    check reference{}.isNil
    reference.clear()
    check reference{}.isNil

  test "empty action targets and typed nil assignments are safe":
    let
      button = newButton("Empty")
      cell = newActionCell()
      item = newMenuItem("Empty")
    var
      menuModel: MenuItemModel
      matrixModel: MatrixItemModel
      emptyResponder: Responder
      emptyClosure: ClosureTarget
      emptyAdapter: ActionAdapter
    check button.target().isNil
    check cell.target().isNil
    check item.target().isNil
    check menuModel.target().isNil
    check matrixModel.target().isNil
    button.target = emptyResponder
    item.target = emptyResponder
    button.target = emptyClosure
    item.target = emptyClosure
    cell.setTarget(emptyClosure)
    button.target = emptyAdapter
    item.target = emptyAdapter
    cell.setTarget(emptyAdapter)
    menuModel.target = emptyAdapter
    matrixModel.target = emptyAdapter
    menuModel.target = emptyClosure
    matrixModel.target = emptyClosure
    check button.target().isNil
    check cell.target().isNil
    check item.target().isNil
    check menuModel.target().isNil
    check matrixModel.target().isNil

  test "nil responder assignment clears a window owner safely":
    let view = newView()
    block:
      let window = newWindow("Back-reference nil owner")
      view.setWindowOwner(window)
      check view.windowBacklink() == Responder(window)
      var empty: Responder
      view.setWindowOwner(empty)
      check view.windowBacklink().isNil
      window.close()

  test "base and derived references share the responder registry":
    var base: BackRef[Responder]
    var derived: BackRef[View]
    block:
      let view = newView()
      base.target = Responder(view)
      derived.target = view
      check base{} == Responder(view)
      check derived{} == view
    check base.isNil
    check derived.isNil

  test "a registry stays bound to its first target after its last link is cleared":
    let
      first = RegistryOwner()
      other = RegistryOwner()
    var reference: BackRef[RegistryOwner]
    reference.set(first, first.first)
    reference.clear()
    expect AssertionDefect:
      reference.set(other, first.first)
    check reference.isNil
    reference.set(first, first.first)
    check reference{} == first
    expect AssertionDefect:
      reference.set(other, first.first)
    check reference{} == first

  test "a reference can switch registries for the same target":
    var reference, copy: BackRef[RegistryOwner]
    block:
      let target = RegistryOwner()
      reference.set(target, target.first)
      copy = reference
      reference.set(target, target.second)
      check reference{} == target
      check copy{} == target
      reference.clear()
      check copy{} == target
    check copy.isNil

  test "returned copied and moved back references clear independently":
    var original, copied, moved: BackRef[View]

    block:
      let target = newView()
      original = observe(target)
      copied = original
      moved = move(original)

      check original.isNil
      check copied{} == target
      check moved{} == target

      original = copied
      original = original
      copied.clear()
      check copied.isNil
      check original{} == target
      check moved{} == target

    check original.isNil
    check copied.isNil
    check moved.isNil

  test "copied back references can be rebound independently":
    var original, copied: BackRef[View]

    block:
      let firstTarget = newView()
      original = observe(firstTarget)
      copied = original

      block:
        let secondTarget = newView()
        original.target = secondTarget
        check original{} == secondTarget
        check copied{} == firstTarget

      check original.isNil
      check original{}.isNil
      check copied{} == firstTarget

      original.target = firstTarget
      copied.target = nil
      check copied.isNil
      check copied{}.isNil
      check original{} == firstTarget

    check original.isNil
    check copied.isNil

  test "dropping the last copied handle unregisters its shared link":
    let target = newView()
    var survivor: BackRef[View]
    block:
      var original = observe(target)
      var copied = original
      survivor = observe(target)
      original.clear()
      check copied{} == target
      copied.clear()
    # Removing the earlier link must update the moved link's registry index.
    survivor.clear()
    check survivor.isNil

  test "back references remain registered through sequence growth and deletion":
    var references, copied: seq[BackRef[View]]

    block:
      let target = newView()
      for index in 0 ..< 257:
        references.add observe(target)
      copied = references
      references.delete(13)
      references[17].clear()
      references[17].target = target

      check references.len == 256
      check copied.len == 257
      for reference in references:
        check reference{} == target
      for reference in copied:
        check reference{} == target

    for reference in references:
      check reference.isNil
    for reference in copied:
      check reference.isNil

  test "view back links do not retain a destroyed superview":
    let child = newView(frame = rect(20, 30, 80, 40))

    block:
      let parent = newView(frame = rect(0, 0, 200, 160))
      parent.addSubview(child)

      check child.superview == parent
      check nimkitResponders.nextResponder(Responder(child)) == Responder(parent)

    check child.superview.isNil
    check nimkitResponders.nextResponder(Responder(child)).isNil

  test "view back links do not retain a destroyed window":
    let content = newView(frame = rect(0, 0, 240, 160))

    block:
      let window = newWindow("Back link", frame = rect(0, 0, 240, 160))
      window.setAutorecalculatesKeyViewLoop(false)
      window.setContentView(content)

      check content.window == Responder(window)
      check nimkitResponders.nextResponder(Responder(content)) == Responder(window)

    check content.window.isNil
    check nimkitResponders.nextResponder(Responder(content)).isNil

  test "closing a window releases animations that reference it":
    var windowRef: BackRef[Window]
    block:
      let window = newWindow("Animated window")
      windowRef.target = window
      let animation = WindowLifetimeAnimation(window: window)
      initAnimationFields(animation, initDuration(seconds = 5))
      require window.startAnimation(animation)
      window.close()
      check not window.startAnimation(animation)
    check windowRef.isNil

  test "an animation can close its window from its completion callback":
    for advance in [false, true]:
      let
        window = newWindow("Close from animation")
        animation = newAnimation(duration = initDuration())
      animation.connect(finished, window, closeAfterAnimation)
      require window.startAnimation(animation)
      if advance:
        check window.drainAnimations() == 1
      else:
        check window.stopAnimation(animation, finished = true)
      check window.isClosed

  test "a popup calls its delegate once and does not retain it":
    let owner = newWindow("Popup delegate owner")
    defer:
      owner.close()

    let popup = owner.newPopupWindow(rect(0, 0, 100, 24), initSize(100, 50))
    var delegateRef: BackRef[Responder]
    block:
      let delegate = PopupCloseDelegate(popup: popup)
      initResponder(delegate)
      discard delegate.withProtocol(PopupCloseDelegateHooks)
      delegateRef.target = Responder(delegate)
      popup.popupDelegate = delegate
    check delegateRef.isNil

    let delegate = PopupCloseDelegate(popup: popup)
    initResponder(delegate)
    discard delegate.withProtocol(PopupCloseDelegateHooks)
    popup.popupDelegate = delegate
    popup.close()
    popup.close()
    check delegate.closes == 1

  test "a hidden application releases its closed windows":
    let app = newApplication("Hidden window lifetime")
    var windowRef: BackRef[Window]
    block:
      let window = newWindow("Hidden window")
      window.setContentView(newView())
      windowRef.target = window
      app.addWindow(window)
      window.makeKeyAndOrderFront()
      require window.isVisible
      app.hide()
      require app.isHidden
      window.close()
    check app.runForFrames(1) == 1
    check app.windows.len == 0
    check app.isHidden
    check windowRef.isNil

  test "laid out standalone trees release their cached views":
    var rootRef, branchRef, leafRef: BackRef[View]

    block:
      let
        root = newView(frame = rect(0, 0, 240, 160))
        branch = newView(frame = rect(10, 10, 120, 80))
        leaf = newView(frame = rect(5, 5, 40, 20))
      rootRef.target = root
      branchRef.target = branch
      leafRef.target = leaf
      branch.addSubview(leaf)
      root.addSubview(branch)
      root.layoutSubtreeIfNeeded()

      check root.layoutInputGeneration() > 0
      check root.generatedLayoutInputs().len > 0
      check leaf.frame == rect(5, 5, 40, 20)

    check rootRef.isNil
    check branchRef.isNil
    check leafRef.isNil

  test "laid out children do not retain a destroyed parent":
    let child = newView(frame = rect(20, 30, 80, 40))
    var parentRef: BackRef[View]

    block:
      let parent = newView(frame = rect(0, 0, 200, 160))
      parentRef.target = parent
      parent.addSubview(child)
      parent.layoutSubtreeIfNeeded()

      check parent.generatedLayoutInputs().len > 0
      check child.superview == parent

    check parentRef.isNil
    check child.superview.isNil
    check nimkitResponders.nextResponder(Responder(child)).isNil

  test "intrinsic layout snapshots do not retain their standalone root":
    var
      rootRef: BackRef[View]
      snapshot: seq[LayoutInput]

    block:
      # Keep lifetime coverage independent of system fonts and their startup cost.
      let root = newIntrinsicLifetimeView()
      rootRef.target = View(root)
      root.layoutSubtreeIfNeeded()
      snapshot = root.generatedLayoutInputs()

      check not root.xLastLayoutSolveDiagnostic.failed
      check snapshot.len == 4
      for input in snapshot:
        check input.kind == likEquation
        check input.source == lisIntrinsic
        for term in input.equation.terms:
          check term.item == View(root)

    check rootRef.isNil
    for input in snapshot:
      for term in input.equation.terms:
        check term.item.isNil

  test "detached trees release before the old root rebuilds its cache":
    let root = newView(frame = rect(0, 0, 240, 160))
    var
      branchRef, leafRef: BackRef[View]
      snapshot: seq[LayoutInput]

    block:
      let
        branch = newView(frame = rect(10, 10, 120, 80))
        leaf = newView(frame = rect(5, 5, 40, 20))
      branchRef.target = branch
      leafRef.target = leaf
      branch.addSubview(leaf)
      root.addSubview(branch)
      root.layoutSubtreeIfNeeded()
      snapshot = root.generatedLayoutInputs()
      check snapshot.len > 0

      branch.removeFromSuperview()
      branch.layoutSubtreeIfNeeded()
      check branch.generatedLayoutInputs().len > 0

    check branchRef.isNil
    check leafRef.isNil
    check root.subviews.len == 0
    for input in snapshot:
      for term in input.equation.terms:
        check term.item.isNil or term.item == root

    root.layoutSubtreeIfNeeded()
    check root.generatedLayoutInputs().len == 0

  test "reparented trees release old caches and reuse current layout inputs":
    var newRootRef, branchRef, leafRef: BackRef[View]

    block:
      let
        newRoot = newView(frame = rect(0, 0, 300, 160))
        branch = newView(frame = rect(10, 10, 120, 80))
        leaf = newView(frame = rect(5, 5, 40, 20))
      newRootRef.target = newRoot
      branchRef.target = branch
      leafRef.target = leaf
      branch.autoresizingMask = {cxWidthSizable}
      branch.addSubview(leaf)
      var oldRootRef: BackRef[View]

      block:
        let oldRoot = newView(frame = rect(0, 0, 240, 160))
        oldRootRef.target = oldRoot
        oldRoot.addSubview(branch)
        oldRoot.layoutSubtreeIfNeeded()
        check oldRoot.generatedLayoutInputs().len > 0

        newRoot.addSubview(branch)
        newRoot.layoutSubtreeIfNeeded()
        check branch.superview == newRoot
        check branch.frame == rect(10, 10, 120, 80)

      check oldRootRef.isNil
      let generation = newRoot.layoutInputGeneration()
      newRoot.layoutSubtreeIfNeeded()
      check newRoot.layoutInputGeneration() == generation

      newRoot.frame = rect(0, 0, 360, 160)
      newRoot.layoutSubtreeIfNeeded()
      check branch.frame == rect(10, 10, 180, 80)
      check leaf.frame == rect(5, 5, 40, 20)

    check newRootRef.isNil
    check branchRef.isNil
    check leafRef.isNil

  test "closing a controlled window restores app routing and releases the controller":
    let app = newApplication()
    var weakController: BackRef[WindowController]
    var weakWindow: BackRef[Window]
    block:
      let controller = newWindowController(newWindow())
      let window = controller.showWindow(app)
      weakController.target = controller
      weakWindow.target = window
      check window in app.windows()
      window.close()
      discard app.runForFrames(1)
      check window notin app.windows()
    check weakController.isNil
    check weakWindow.isNil

  test "a reopened window holds its controller only through close":
    let window = newWindow()
    let delegate = newResponder()
    window.delegate = delegate
    var weakController: BackRef[WindowController]
    block:
      let controller = newWindowController(window)
      weakController.target = controller
      check controller.close()
      check window.delegate() == DynamicAgent(delegate)
      discard controller.showWindow()
      check window.delegate() == DynamicAgent(controller)
    require not weakController.isNil
    window.close()
    check weakController.isNil
    check window.delegate() == DynamicAgent(delegate)

  test "mounted collection children lose their owner when the collection is released":
    var item: CollectionItemView
    var header: CollectionSupplementaryView
    block:
      let collection = newCollectionView(frame = rect(0, 0, 260, 140))
      collection.itemCount = 2
      collection.layoutSubtreeIfNeeded()
      item = CollectionItemView(collection.itemViewAtIndex(0))
      header =
        CollectionSupplementaryView(collection.supplementaryView(cskHeader, "main"))
      require not item.isNil
      check item.collectionView() == collection
      check header.collectionView() == collection
    check item.collectionView().isNil
    check header.collectionView().isNil

  test "a retained file table and location field do not own their browser":
    var table: TableView
    var field: TextField
    block:
      let browser = newFileBrowser()
      table = browser.tableView()
      field = browser.locationField()
      check table.dataSource() == DynamicAgent(browser)
      check table.delegate() == DynamicAgent(browser)
    check table.delegate().isNil
    check table.dataSource().isNil
    check field.sendAction()

  test "color controls release tab bars, palette and editing targets":
    var pickerRef, sourceRef, popupRef: BackRef[View]
    var okay: Button
    var slider: Slider
    var menu: Menu
    block:
      let source = newColorWell()
      let picker = newColorPicker(source)
      let popup = newPopupColorWell()
      pickerRef = observe(picker)
      sourceRef = observe(source)
      popupRef = observe(popup)
      okay = picker.okayButton()
      slider = picker.rgbaSlider(0)
      menu = popup.menu()
    check pickerRef.isNil
    check sourceRef.isNil
    check popupRef.isNil
    check okay.sendAction()
    check slider.sendAction()
    check menu.items().len > 0

  test "dropping an inspector releases its observed subtree without a panel close":
    var rootRef, inspectorRef: BackRef[View]
    block:
      let root = newView()
      let inspector = newViewInspector(root)
      root.addSubview(newButton("Run"))
      inspector.selectView(root.subviews[0])
      rootRef = observe(root)
      inspectorRef = observe(inspector)
    check inspectorRef.isNil
    check rootRef.isNil

proc observeHistory(manager: UndoManager): BackRef[Responder] =
  # A marker held only by the history lets us observe the manager's lifetime.
  let marker = newResponder()
  result.target = marker
  manager.registerUndo(
    proc() =
      discard marker
  )

suite "NimKit undo ownership":
  test "text and resource snapshots release private histories with their owners":
    var textHistory, resourceHistory: BackRef[Responder]
    block:
      let storage = newTextStorage("before")
      storage.undoManager = newUndoManager()
      textHistory = observeHistory(storage.undoManager())
      storage.replace(initTextRange(0, 6), "after")
      check storage.undoManager().undoCount == 2

      let document = newResourceDocument("tests.history")
      resourceHistory = observeHistory(document.undoManager())
      check document.insertView(initViewNodeResource(resourceId("root"), kind = "view")).applied
      check document.undoManager().undoCount == 2

    check textHistory.isNil
    check resourceHistory.isNil

  test "a shared undo history can outlive its editing targets":
    let history = newUndoManager()
    block:
      let storage = newTextStorage("before")
      storage.undoManager = history
      storage.replace(initTextRange(0, 6), "after")
      let document = newResourceDocument("tests.history", undoManager = history)
      check document.insertView(initViewNodeResource(resourceId("root"), kind = "view")).applied
    check history.performUndo()
    check history.performUndo()
    check not history.canRedo()
