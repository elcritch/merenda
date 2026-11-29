import std/unittest
import sigils/[core, reactive, selectors]
import merenda/nimkit/[controls, directviews, text, view]
from merenda/nimkit/accessibility import nil
from merenda/nimkit/responder import asDynamicAgent

static:
  doAssert not compiles(controls.newWindow("unrelated"))
  doAssert not declared(sharedApplication)

proc newBadge(_: typedesc[Label]): Label =
  newLabel("Status")

proc newBadge(_: typedesc[Button]): Button =
  newButton("Action")

from merenda/nimkit/app import
  Document, DocumentController, ViewController, ViewControllerLoading, makeView,
  initDocument, initDocumentController, addDocument, documentForFileUrl, undoManagerFor,
  registerValueChange, performUndo, documentEdited, initViewController, view,
  animationGroup, ms, acEaseInOut, start, stop, finished, UndoManager,
  UndoManagerEvents, stateDidChange
from merenda/nimkit/core import atLeft, color, initIntrinsicSize, ssSelected
from merenda/nimkit/containers import
  newStackView, StackView, initStackViewFields, addArrangedSubview

from merenda/nimkit/tables import
  TableView, TableColumn, TableViewDataSource, numberOfRows, textForCell, newTableView,
  newTableColumn, `dataSource=`, addColumn, rowCount, rowTextForSummary,
  TableViewDelegate, shouldSelectTableRow, `delegate=`, `selectionMode=`,
  TableSelectionMode, tsmNone, tsmSingle, tsmMultiple, tsmExtended, activateItemAtIndex,
  selectedIndex, TableViewState, captureState, restoreState
from merenda/nimkit/themes import
  controlStyle, fill, initAppearance, initStyleSelector, srRowItem, srView, StyleFill,
  StyleTextColor, `[]=`

static:
  doAssert [tsmNone, tsmSingle, tsmMultiple, tsmExtended] == [
    TableSelectionMode.lsmNone, TableSelectionMode.lsmSingle,
    TableSelectionMode.lsmMultiple, TableSelectionMode.lsmExtended,
  ]

type ConsumerViewController = ref object of ViewController
  loaded: View

protocol ConsumerViewLoading of ViewControllerLoading:
  method makeView(controller: ConsumerViewController): View =
    controller.loaded

type ConsumerTableSource = ref object of Responder
  labels: seq[string]

protocol ConsumerTableData of TableViewDataSource:
  method numberOfRows(source: ConsumerTableSource, table: TableView): int =
    source.labels.len

  method textForCell(
      source: ConsumerTableSource, table: TableView, row: int, column: TableColumn
  ): string =
    source.labels[row]

protocol ConsumerTableSelection of TableViewDelegate:
  method shouldSelectTableRow(
      source: ConsumerTableSource, table: TableView, row: int
  ): bool =
    row == 1

type MeasuredView = ref object of View
  preferredWidth: float32

protocol ConsumerLayout of ViewLayoutProtocol:
  method layoutStyleContext(panel: MeasuredView): StyleContext =
    controlStyle(srView, classes = @["measured"])

  method layoutIntrinsicContentSize(panel: MeasuredView): IntrinsicSize =
    initIntrinsicSize(panel.preferredWidth, 24.0)

proc enableOnCompletion(button: Button) {.slot.} =
  button.enabled = true

suite "Granular NimKit dynlib imports":
  test "native responder links preserve consumer subtypes and expire with the controller":
    type Controller = ref object of Responder
      labels: seq[string]

    let button = newButton("Run")
    let base: Responder = button
    check base of Button
    check toOpaque(base, Button) == button
    block:
      let controller = Controller(labels: @["Ready"])
      initResponder(controller)
      setNextResponder(base, controller)
      let linked = nextResponder(base)
      check linked of Controller
      check Controller(linked).labels == @["Ready"]
      check not (linked of Button)
    check nextResponder(base).isNil

  test "a native parent retains a consumer view and returns its concrete subtype":
    type InspectorPanel = ref object of View
      labels: seq[string]

    let parent = newView()
    block:
      let panel = InspectorPanel(labels: @["Tools"])
      panel.initViewFields()
      parent.addSubview(panel)
    let children = parent.subviews()
    check children.len == 1
    check children[0] of InspectorPanel
    check InspectorPanel(children[0]).labels == @["Tools"]
    check not (children[0] of Button)

  test "the native document controller retains a consumer document":
    type Notes = ref object of Document
      paragraphs: seq[string]

    let controller = DocumentController()
    controller.initDocumentController(nil)
    let path = "/tmp/example.notes"
    block:
      let document = Notes(paragraphs: @["draft"])
      document.initDocument(path, "notes", "example.notes")
      controller.addDocument(document)
    let found = controller.documentForFileUrl(path)
    check found of Notes
    check Notes(found).paragraphs == @["draft"]

  test "undo on a native document applies a client edit and updates its edited state":
    let document = Document()
    document.initDocument()
    let history = document.undoManagerFor()
    let status = newLabel()
    proc noteUndoChange(label: Label, sender: UndoManager) {.slot.} =
      label.text = "Changed"

    check UndoManagerEvents.signals.len == 1
    connect(history, stateDidChange, status, noteUndoChange)
    var text = "edited"
    history.registerValueChange(
      proc(value: string) =
        text = value,
      "original",
      "Edit",
    )
    check document.documentEdited
    check history.performUndo()
    check status.text == "Changed"
    check text == "original"
    check not document.documentEdited

  test "native lazy view loading dispatches to a consumer controller":
    let controller = ConsumerViewController(loaded: newView())
    controller.initViewController(nil)
    discard controller.withProtocol(ConsumerViewLoading)
    check controller.view() == controller.loaded

  test "a native stack keeps a consumer stack subtype and its arranged children":
    type FileRow = ref object of StackView
      filename: string

    let parent = newStackView()
    block:
      let row = FileRow(filename: "settings.nim")
      row.initStackViewFields()
      row.addArrangedSubview(newButton("Open"))
      parent.addArrangedSubview(row)
    let row = parent.subviews()[0]
    check row of FileRow
    check FileRow(row).filename == "settings.nim"
    check row.subviews().len == 1
    check row.subviews()[0] of Button

  test "a consumer canvas subclass records drawing operations in the library":
    type Sketch = ref object of CanvasView
      title: string

    let parent = newView()
    block:
      let sketch = Sketch(title: "Draft")
      sketch.initCanvasViewFields()
      let context = sketch.getContext2D()
      context.fillStyle = color(0.2, 0.4, 0.6)
      context.fillRect(0, 0, 20, 20)
      parent.addSubview(sketch)
    let restored = parent.subviews()[0]
    check restored of Sketch
    check Sketch(restored).title == "Draft"
    check Sketch(restored).getContext2D().len == 1

  test "a constraint built by the consumer is activated by the native layout engine":
    let parent = newView()
    let child = newView()
    parent.addSubviews(autoNames(child))
    check child.identifier == "child"

    activateConstraints:
      child[atLeft] == parent[atLeft] + 12.0
    let activeConstraints = parent.constraints()
    check activeConstraints.len == 1
    deactivateConstraints(activeConstraints)
    check parent.constraints().len == 0

  test "a native table reads rows through the consumer data source protocol":
    let source = ConsumerTableSource(labels: @["One", "Two"])
    initResponder(source)
    discard source.withProtocol(ConsumerTableData)
    let table = newTableView()
    table.addColumn(newTableColumn("title", "Title"))
    table.dataSource = source
    check table.rowCount() == 2
    check table.rowTextForSummary(1) == "Two"

  test "native table selection respects a consumer delegate":
    let source = ConsumerTableSource(labels: @["Disabled", "Enabled"])
    initResponder(source)
    discard source.withProtocol(ConsumerTableData)
    discard source.withProtocol(ConsumerTableSelection)
    let table = newTableView()
    table.dataSource = source
    table.delegate = source
    table.selectionMode = tsmSingle

    table.activateItemAtIndex(0)
    check table.selectedIndex() == -1
    table.activateItemAtIndex(1)
    check table.selectedIndex() == 1

  test "the public table state protocol round-trips native column records":
    let table = newTableView()
    table.addColumn(newTableColumn("title", "Title"))
    var state: TableViewState = asDynamicAgent(table).captureState()
    require state.columns.len == 1
    check state.columns[0].identifier == "title"
    state.columns[0].width = 173.0
    asDynamicAgent(table).restoreState(state)
    check asDynamicAgent(table).captureState().columns[0].width == 173.0

  test "native animation applies view properties and calls an opaque widget slot":
    let button = newButton("Animate")
    let panel = newView(frame = rect(0, 0, 40, 20))
    button.enabled = false

    let animation = animationGroup(duration = 100.ms, curve = acEaseInOut):
      panel.frame = rect(0, 0, 80, 40)
      panel.alphaValue = 0.5
    animation.connect(finished, button, enableOnCompletion)
    animation.start()
    check panel.frame == rect(0, 0, 40, 20)
    check panel.alphaValue == 1.0
    check not button.enabled

    animation.stop(true)
    check panel.frame == rect(0, 0, 80, 40)
    check panel.alphaValue == 0.5
    check button.enabled

    animation.disconnect(finished, button, enableOnCompletion)
    button.enabled = false
    animation.start()
    animation.stop(true)
    check not button.enabled

  test "keyed buttons retain their identity and state across a reorder":
    let host = newDirectView()
    var buttons: array[2, Button]

    proc render(order: openArray[int]) =
      host.viewBody:
        HStack:
          for id in order:
            keyed(id):
              Button($id):
                buttons[id] = this

    render([0, 1])
    let
      original = buttons
      firstView: View = buttons[0]
    check not firstView.isNil
    buttons[0].state = bsOn

    render([1, 0])
    check buttons[0] == original[0]
    check buttons[1] == original[1]
    check buttons[0].state == bsOn

  test "DirectViews retains an app-defined view without a native widget adapter":
    type InspectorPanel = ref object of View
      visits: int

    proc newInspectorPanel(): InspectorPanel =
      result = InspectorPanel()
      result.initViewFields()

    let host = newDirectView()
    var panel: InspectorPanel
    for i in 1 .. 2:
      host.viewBody:
        InspectorPanel:
          inc this.visits
          if panel.isNil:
            panel = this
          check this == panel
          check this.visits == i

  test "a retained widget cannot be read as an incompatible opaque type":
    let host = newDirectView()
    host.viewBody:
      Badge(Label):
        this.text = "Ready"
    expect ValueError:
      host.viewBody:
        Badge(Button):
          this.state = bsOn

  test "a native button dispatches a typed action to the client":
    let
      host = newDirectView()
      status = newLabel("Ready")
    var button: Button
    host.viewBody:
      Button("Click"):
        button = this
        this.onAction(status) do(sender: Button, receiver: Label):
          receiver.text = "Clicked"

    check button.sendAction()
    check status.text == "Clicked"

  test "native control bindings dispatch to the matching widget type":
    let switchButton = newSwitchButton()
    check switchButton.state == bsOff
    switchButton.state = bsOn
    check switchButton.state == bsOn

    let indicator = newProgressIndicator()
    indicator.value = 0.25'f32
    check indicator.value == 0.25'f32

  test "native accessibility queries and notifications use the generated declarations":
    let
      root = newView()
      child = newView()
      status = newLabel("Ready")
    proc noteNotification(
        label: Label, notification: accessibility.AccessibilityNotification
    ) {.slot.} =
      label.text = $notification

    root.addSubview(child)
    discard
      child.withProtocol(accessibility.init(accessibility.DefaultAccessibilityProtocol))
    accessibility.`accessibilityLabel=`(child, "Tools")
    check accessibility.accessibilityLabel(child) == "Tools"
    check accessibility.orderedAccessibilityElements(root) == @[child]
    var descendants: seq[View]
    for view in accessibility.accessibilityDescendants(root):
      descendants.add view
    check descendants == @[child]

    connect(
      child, accessibility.accessibilityNotificationPosted, status, noteNotification
    )
    accessibility.postAccessibilityNotification(child, accessibility.anValueChanged)
    check status.text == $accessibility.anValueChanged

  test "a native text edit emits the generated text field signal":
    let
      field = newTextField()
      status = newLabel("Ready")
    proc noteChange(label: Label, sender: DynamicAgent) {.slot.} =
      label.text = "Changed"

    connect(field, textDidChange, status, noteChange)
    let insertText = selector[string, tuple[]]("insertText")
    discard asDynamicAgent(field).send(insertText, "x")
    check field.stringValue == "x"
    check status.text == "Changed"

  test "a failed client body leaves the library ready for another update":
    let host = newDirectView()
    var button: Button
    expect ValueError:
      host.viewBody:
        Button("First"):
          button = this
          raise newException(ValueError, "stop composing")

    host.viewBody:
      Button("Recovered"):
        check this == button

  test "a failing client setter preserves its exception and can apply the next value":
    let scope = newBindingScope()
    defer:
      scope.dispose()
    let count = newSigil(1)
    let field = newTextField()
    proc showCount(field: TextField, value: int) =
      if value < 0:
        raise newException(ValueError, "negative count")
      field.stringValue = $value

    scope.bindValue("count", count, field, showCount)
    check field.stringValue == "1"
    count <- -1
    expect ValueError:
      scope.flushBindings()
    count <- 2
    scope.flushBindings()
    check field.stringValue == "2"

  test "registering the same editor binding preserves a provisional edit":
    let scope = newBindingScope()
    defer:
      scope.dispose()
    let
      changes = newSigil(0)
      model = newTextField("committed")
      editor = newTextField()
    proc modelText(field: TextField): string =
      field.stringValue

    proc keepDraft(field: TextField, value: string) =
      discard

    proc register() =
      scope.bindTextField("draft", changes, model, modelText, editor, keepDraft)

    register()
    check editor.stringValue == "committed"
    editor.stringValue = "draft in progress"
    register()
    check editor.stringValue == "draft in progress"

  test "typed appearance rules can be installed on a native table":
    let table = newTableView()
    let classes = @["native-table"]
    let rowStyle = initStyleSelector(srRowItem, {ssSelected}, classes = classes)
    var appearance = initAppearance()
    let originalTheme = appearance.theme
    appearance[rowStyle, StyleFill] = fill(color(0.1, 0.2, 0.3, 0.4))
    check appearance.theme != originalTheme
    let fillTheme = appearance.theme
    appearance[rowStyle, StyleTextColor] = color(1, 1, 1, 1)
    check appearance.theme != fillTheme

    table.styleClasses = classes
    table.appearance = appearance
    check table.styleClasses == classes
    check table.appearance.theme == appearance.theme

  test "the public layout protocol measures a consumer view":
    let panel = MeasuredView(preferredWidth: 132.0)
    panel.initViewFields()
    discard panel.withProtocol(ConsumerLayout)
    check panel.send(layoutStyleContext(), ()).classes == @["measured"]
    check panel.resolvedIntrinsicContentSize() == initIntrinsicSize(132.0, 24.0)
