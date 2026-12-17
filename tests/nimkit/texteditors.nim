import std/[strutils, unicode, unittest]

import figdraw

import merenda/nimkit

import ../../examples/texteditor_demo

let
  TitleColor = color(0.95, 0.42, 0.78, 1.0).rgba
  LinkColor = color(0.1, 0.58, 0.95, 1.0).rgba
  LeadColor = color(0.1, 0.58, 0.95, 1.0).rgba
  EmphasisColor = color(0.95, 0.56, 0.24, 1.0).rgba
  AttachmentColor = color(0.58, 0.27, 0.85, 1.0).rgba

proc demoSourceRange(needle: string): Slice[int] =
  let range = demoTextRange(needle)
  int(range.location) .. int(range.location + range.length - 1)

proc hasFill(
    nodes: openArray[Fig], range: Slice[int], color: ColorRGBA
): tuple[matched, total: int] =
  # TextView emits one retained fragment per visual line. Glyph source ranges
  # remain document-relative even though sourceRunes is omitted from each slice.
  for sourceIndex in range:
    inc result.total
    var matched = false
    for node in nodes:
      if node.kind != nkText:
        continue
      for glyphIndex in 0 ..< node.textLayout.glyphCount():
        let glyph = node.textLayout.arrangedGlyph(glyphIndex)
        if sourceIndex >= glyph.source.runeStart and sourceIndex < glyph.source.runeEnd:
          for spanIndex, span in node.textLayout.spans:
            if glyphIndex in span:
              let fill = node.textLayout.spanColors[spanIndex]
              if fill.kind == flColor and fill.color == color:
                matched = true
    if matched:
      inc result.matched

proc layoutDemo(demo: TextEditorDemo) =
  discard demo.window.buildRenders()

proc centerPoint(view: View): Point =
  let bounds = view.bounds()
  initPoint(bounds.size.width / 2.0'f32, bounds.size.height / 2.0'f32)

proc windowPointFor(demo: TextEditorDemo, view: View, localPoint: Point): Point =
  demo.root.pointFromView(localPoint, view)

proc clickView(demo: TextEditorDemo, view: View): bool =
  demo.layoutDemo()
  let point = demo.windowPointFor(view, view.centerPoint())
  result = demo.window.clickAt(point)

proc clickComboItem(demo: TextEditorDemo, index: int): bool =
  demo.layoutDemo()
  let combo = demo.insetChoice
  if not demo.window.clickAt(demo.windowPointFor(combo, combo.centerPoint())):
    return false
  if not combo.popupOpen():
    return false
  let
    itemRect = combo.popupItemRect(combo.bounds(), index)
    itemPoint = initPoint(
      itemRect.origin.x + itemRect.size.width / 2.0'f32,
      itemRect.origin.y + itemRect.size.height / 2.0'f32,
    )
    windowPoint = demo.windowPointFor(combo, itemPoint)
  discard demo.window.mouseDownAt(windowPoint)
  result = demo.window.mouseUpAt(windowPoint)

suite "nimkit text editors":
  test "measuring an idle editor stops requesting frames after layout":
    let editor = newTextEditor(frame = rect(0, 0, 260, 64), richText = false)
    editor.minimumDocumentSize = initSize(0, 0)
    for draft in ["", "A wrapped draft ".repeat(12)]:
      editor.stringValue = draft
      # Drawing can finish text layout and request a follow-up measurement.
      discard editor.buildRenderScene()
      discard editor.buildRenderScene()
      check not editor.needsDisplayUpdateInSubtree()

  test "multiline edits and keyboard movement keep the insertion point in view":
    let
      editor = newTextEditor(frame = rect(0, 0, 260, 64))
      text = editor.textView()
      scroll = editor.scrollView()
    editor.minimumDocumentSize = initSize(0, 0)
    editor.layoutSubtreeIfNeeded()

    proc caretVisible(): bool =
      let
        caret = text.layoutManager().caretRect(text.insertionPoint())
        visible = scroll.clipView().documentVisibleRect()
      caret.minY >= visible.minY - 1 and caret.maxY <= visible.maxY + 1

    text.insertTextValue("A short line\n".repeat(12) & "Last line")
    check scroll.contentOffset().y > 0
    check caretVisible()
    let bottom = scroll.contentOffset().y
    for _ in 0 ..< 12:
      text.moveUpText()
      check caretVisible()
    check scroll.contentOffset().y < bottom
    let top = scroll.contentOffset().y
    for _ in 0 ..< 12:
      text.moveDownText()
      check caretVisible()
    check scroll.contentOffset().y > top
    text.moveToEndOfDocumentText()
    text.insertTextValue("\n")
    check caretVisible()

  test "nowrap editor sizes document to chrome-adjusted viewport":
    let
      editor =
        newTextEditor("short\n".repeat(40), frame = rect(0, 0, 360, 120), wraps = false)
      gutter = newView(frame = rect(0, 0, 52, 1))
      scroll = editor.scrollView()

    scroll.verticalHeaderView = gutter
    editor.minimumDocumentSize = initSize(0, 0)
    editor.layoutSubtreeIfNeeded()

    check not scroll.verticalScrollerRect().isEmpty
    check scroll.horizontalScrollerRect().isEmpty
    check abs(scroll.maximumContentOffset().x) <= 0.001'f32
    check abs(scroll.documentSize().width - scroll.viewportSize().width) <= 0.001'f32

    for width in [320.0'f32, 280.0'f32, 360.0'f32]:
      editor.frame = rect(0, 0, width, 120)
      editor.layoutSubtreeIfNeeded()
      check not editor.needsUpdateConstraints
      check not editor.needsLayout
      check editor.layoutFeedbackCycles() == 0

  test "text editor demo rich text reaches FigDraw glyph fills":
    let
      demo = newTextEditorDemo(newApplication())
      nodes = demo.window.buildRenders()[DefaultDrawLevel].nodes

    for (text, fill) in [
      (TitleText, TitleColor),
      (LinkText, LinkColor),
      (LeadText, LeadColor),
      (EmphasisText, EmphasisColor),
      (AttachmentText, AttachmentColor),
    ]:
      let matched = nodes.hasFill(demoSourceRange(text), fill)
      checkpoint text
      check matched.total == text.runeLen
      check matched.matched == matched.total

  test "text editor demo editing controls dispatch from user mouse events":
    let demo = newTextEditorDemo(newApplication())

    check demo.summary.text.contains("Wrap: true")
    check demo.summary.text.contains("Rich text: true")

    check demo.clickView(demo.wrapCheck)
    check demo.wrapCheck.state == bsOff
    check not demo.editor.wraps
    check demo.summary.text.contains("Wrap: false")

    check demo.clickView(demo.richCheck)
    check demo.richCheck.state == bsOff
    check not demo.editor.richText
    check demo.summary.text.contains("Rich text: false")

    check demo.clickComboItem(2)
    check demo.insetChoice.indexOfSelectedItem() == 2
    check demo.editor.textInsets == insets(14.0, 18.0, 14.0, 18.0)

    demo.selectDemoRange(EmphasisText)
    let selected = demo.editor.selectedRange()
    check demo.clickView(demo.tintButton)
    let styled = demo.editor.textStorage().attributesAt(int(selected.location))
    check styled.foregroundColor == color(0.0, 0.85, 0.95, 1.0)
    check styled.underline

    check demo.clickView(demo.resetButton)
    check demo.editor.stringValue() == IntroText
    check demo.editor.selectedRange() == initTextRange(0, 0)
    check demo.featureStatus.text.startsWith("Ready:")

  test "text editor demo feature buttons dispatch from user mouse events":
    let demo = newTextEditorDemo(newApplication())

    check demo.clickView(demo.serviceButton)
    check demo.textDelegate.serviceCount == 1
    check demo.editor.stringValue().contains("IT SUPPORTS")
    check demo.featureStatus.text.startsWith("Service 1:")

    check demo.clickView(demo.copyButton)
    check not demo.lastPasteboard.isNil
    check PasteboardTypeString in demo.lastPasteboard.types()
    check PasteboardTypeTextStorage in demo.lastPasteboard.types()
    check demo.featureStatus.text.startsWith("Pasteboard:")

    check demo.clickView(demo.dragButton)
    check not demo.lastDraggingSession.isNil
    check demo.lastDraggingSession.items().len > 0
    check demo.lastDraggingSession.promisedFileItems().len > 0
    check demo.featureStatus.text.contains("promises:")

    check demo.clickView(demo.linkButton)
    check demo.editor.selectedRange() == demoTextRange(LinkText)
    check demo.featureStatus.text.startsWith("Opened link:")

    check demo.clickView(demo.pagesButton)
    check demo.featureStatus.text.startsWith("Pages:")
    check demo.featureStatus.text.contains("visible:")
    check demo.featureStatus.text.contains("line:")

    check demo.clickView(demo.documentButton)
    check demo.editor.selectedRange() == demoTextRange(AttachmentText)
    check demo.lastOpenedDocument == demo.attachmentDocument
    check demo.featureStatus.text == "Document hook: " & AttachmentUrl
