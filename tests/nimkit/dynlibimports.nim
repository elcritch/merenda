import std/unittest
import sigils/[reactive, selectors]
import merenda/nimkit/[controls, directviews, text, view]

static:
  doAssert not compiles(controls.newWindow("unrelated"))
  doAssert not declared(sharedApplication)

proc newBadge(_: typedesc[Label]): Label =
  newLabel("Status")

proc newBadge(_: typedesc[Button]): Button =
  newButton("Action")

from merenda/nimkit/app import
  Document, DocumentController, ViewController, ViewControllerLoading, makeView,
  initDocument, initDocumentController, addDocument, documentForFileUrl,
  initViewController, view

type ConsumerViewController = ref object of ViewController
  loaded: View

protocol ConsumerViewLoading of ViewControllerLoading:
  method makeView(controller: ConsumerViewController): View =
    controller.loaded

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

  test "native lazy view loading dispatches to a consumer controller":
    let controller = ConsumerViewController(loaded: newView())
    controller.initViewController(nil)
    discard controller.withProtocol(ConsumerViewLoading)
    check controller.view() == controller.loaded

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
