import std/unittest

import sigils/core
import sigils/selectors

import merenda/nimkit

var pasteboardCount = 0

proc fileDrag(
    paths: openArray[string], operations = {dgoCopy, dgoMove}
): DraggingSession =
  ## A drag of files on its own pasteboard, as a file manager would start.
  inc pasteboardCount
  var items: seq[DraggingItem]
  for path in paths:
    items.add initDraggingItem(PasteboardTypeFile, initPasteboardFileItem(path))
  beginDraggingSession(
    nil, items, operations, "nimkit.test.dropzone." & $pasteboardCount
  )

suite "NimKit drop zones":
  test "a drop zone is at least its minimum size and fits its text":
    let zone = newDropZone("Drop a manuscript here", "PDF, Word or Org")
    let size = zone.sizeThatFits()
    check size.width >= 160.0'f32
    check size.height >= 112.0'f32
    check size.width > textNaturalSize("Drop a manuscript here").width

  test "files dragged over the zone light it up and arrive on drop":
    let
      zone = newDropZone("Drop files")
      session = fileDrag(["/papers/a.pdf", "/papers/b.org", "/papers/a.pdf"])
    var received: seq[string]
    zone.onDrop = proc(zone: DropZone, files: seq[string]) =
      received = files

    check session.updateDraggingSession(initPoint(10, 10), zone) == {dgoCopy}
    check zone.targeted
    check ssHighlighted in zone.widgetStateSet()
    check session.performDraggingOperation(zone)
    check received == @["/papers/a.pdf", "/papers/b.org"]
    check zone.droppedFiles() == received
    check not zone.targeted

  test "leaving without a drop clears the highlight":
    let
      zone = newDropZone("Drop files")
      other = newView()
      session = fileDrag(["/papers/a.pdf"])
    discard session.updateDraggingSession(initPoint(10, 10), zone)
    check zone.targeted
    discard session.updateDraggingSession(initPoint(10, 10), other)
    check not zone.targeted

  test "drags without files are refused":
    inc pasteboardCount
    let
      zone = newDropZone("Drop files")
      session = beginDraggingSession(
        nil,
        [initDraggingItem(PasteboardTypeString, initPasteboardStringItem("text"))],
        {dgoCopy},
        "nimkit.test.dropzone." & $pasteboardCount,
      )
    check session.updateDraggingSession(initPoint(10, 10), zone) == NoDragOperations
    check not zone.targeted
    check not session.performDraggingOperation(zone)

  test "apps can show the highlight and hand over files themselves":
    let zone = newDropZone("Drop files")
    var received: seq[string]
    zone.onDrop = proc(zone: DropZone, files: seq[string]) =
      received = files
    zone.targeted = true
    check ssHighlighted in zone.widgetStateSet()
    zone.receiveFiles(@["/papers/c.docx"])
    check received == @["/papers/c.docx"]
    check not zone.targeted

  test "a click sends the action, for opening a file chooser":
    let
      window = newWindow("Drop", frame = rect(0, 0, 300, 200))
      root = newView(rect(0, 0, 300, 200))
      zone = newDropZone("Drop files", frame = rect(20, 20, 200, 120))
      action = actionSelector("dropZoneTestChoose")
    var clicks = 0
    proc countClick(sender: DynamicAgent) =
      inc clicks

    zone.target = newActionTarget(action, countClick)
    zone.action = action
    root.addSubview(zone)
    window.setContentView(root)
    check window.mouseDownAt(initPoint(100, 80))
    check window.mouseUpAt(initPoint(100, 80))
    check clicks == 1

  test "a drop zone cannot move or delete the source files":
    let zone = newDropZone("Drop files")
    for operation in [dgoMove, dgoDelete]:
      let session = fileDrag(["/papers/a.pdf"], {operation})
      check session.updateDraggingSession(initPoint(10, 10), zone) == NoDragOperations
      check not zone.targeted
      check not session.performDraggingOperation(zone)
    check zone.droppedFiles().len == 0

  test "disabling a zone mid-drag clears its highlight on rejection":
    let zone = newDropZone("Drop files")
    let session = fileDrag(["/papers/a.pdf"])
    require session.updateDraggingSession(initPoint(10, 10), zone) == {dgoCopy}
    zone.enabled = false
    check not session.performDraggingOperation(zone)
    check not zone.targeted
    check zone.droppedFiles().len == 0
