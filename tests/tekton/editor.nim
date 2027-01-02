import std/[options, os, strutils, unittest]

import merenda/foundation/backrefs
import merenda/nimkit
import tekton/tekton

proc editorBundle(): ResourceBundle =
  result = initResourceBundle("tests.resource-editor-window")
  result.views =
    @[
      initViewNodeResource(
        resourceId("editor.root"),
        kind = "stackView",
        properties = [
          resourceProperty("frame", resourceValue(rect(16, 16, 360, 220))),
          resourceProperty("orientation", resourceValue("laVertical")),
          resourceProperty("spacing", resourceValue(8.0'f32)),
        ],
        children = [
          initViewNodeResource(
            resourceId("editor.button"),
            kind = "button",
            properties = [resourceProperty("title", resourceValue("Original"))],
          )
        ],
      )
    ]

proc propertyRow(
    editor: ResourceEditor, name: string
): Option[ResourceEditorPropertyRow] =
  for row in editor.propertyRows():
    if row.descriptor.name == name:
      return some(row)

suite "Tekton resource editor":
  test "generic resource values parse and retain invalid text":
    let
      parsedRect = parseResourceValue("1, 2, 30, 40", {rvRect})
      parsedBool = parseResourceValue("false", {rvBool})
      invalidBool = parseResourceValue("not a bool", {rvBool})

    check parsedRect.parsed
    check parsedRect.value.rectValue == rect(1, 2, 30, 40)
    check parsedBool.parsed
    check not parsedBool.value.boolValue
    check not invalidBool.parsed
    check invalidBool.value.kind == rvString
    check invalidBool.value.stringValue == "not a bool"

  test "property edits retain parsed payloads in the draft and return value":
    let
      document = newResourceEditorDocument(editorBundle())
      editor = newResourceEditor(document)
      buttonId = resourceId("editor.button")

    for (name, text, expected, parsed) in [
      ("title", "Changed", resourceValue("Changed"), true),
      ("enabled", "false", resourceValue(false), true),
      (
        "backgroundColor",
        "0.25, 0.5, 0.75, 1",
        resourceValue(color(0.25, 0.5, 0.75, 1)),
        true,
      ),
      ("frame", "1, 2, 30, 40", resourceValue(rect(1, 2, 30, 40)), true),
      ("enabled", "not a bool", resourceValue("not a bool"), false),
    ]:
      let edited = editor.commitPropertyText(buttonId, name, text)
      check edited.edit.applied
      check edited.parsed == parsed
      check edited.value == expected
      check document.resources().viewProperty(buttonId, name).value == expected

  test "editor exposes palette hierarchy inspector and stable valid preview":
    let
      document = newResourceEditorDocument(editorBundle())
      editor = newResourceEditor(document)
      buttonId = resourceId("editor.button")

    check editor.paletteKinds() == @ResourceEditorPaletteKinds
    check editor.hierarchyView().outlineItemIdentifiers().len == 2
    check editor.hasPreview()
    check editor.previewRevision() == 0
    check Button(editor.previewInstance().view(buttonId)).title() == "Original"
    let previewButton = editor.previewInstance().view(buttonId)

    let window = editor.newResourceEditorWindow()
    discard window.buildRenders()
    check window.contentView() == editor.rootView()
    check editor.previewSurface().frame().size.width > 0.0

    let geometry = editor.previewGeometry(buttonId)
    check geometry.found
    check geometry.view == previewButton
    let hoverPoint = previewButton.pointToView(initPoint(2, 2), editor.previewSurface())
    discard window.mouseMovedAt(previewButton.pointToWindow(initPoint(2, 2)))
    let hover = editor.previewHitTest(hoverPoint)
    check hover.found
    check hover.resourceId == buttonId
    check editor.hoveredResourceId() == some(buttonId)
    check editor.hoverGeometry().frameInReferenceView == geometry.frameInReferenceView
    discard window.mouseMovedAt(editor.rootView().pointToWindow(initPoint(2, 2)))
    check editor.hoveredResourceId().isNone

    check editor.selectResource(buttonId)
    check editor.hasPreviewSelection()
    check editor.propertyRow("title").get().text == "Original"

    let invalid = editor.commitPropertyText(buttonId, "enabled", "not a bool")
    check invalid.edit.applied
    check not invalid.parsed
    check not document.resources().draftIsValid()
    check document.resources().revision() == 1
    check editor.previewRevision() == 0
    check editor.previewInstance().view(buttonId) == previewButton
    check editor.propertyRow("enabled").get().text == "not a bool"
    check editor.propertyRow("enabled").get().propertyEditorKind() == rpekText
    check editor.diagnosticRows().len > 0
    check editor.hasPreviewSelection()

    let valid = editor.commitPropertyText(buttonId, "enabled", "false")
    check valid.edit.applied
    check valid.parsed
    check document.resources().draftIsValid()
    check editor.previewRevision() == 2
    check editor.previewInstance().view(buttonId) == previewButton
    check not Button(editor.previewInstance().view(buttonId)).enabled()
    check document.resources().selectedResourceIds() == @[buttonId]
    check document.isDocumentEdited()

  test "palette insertion commits through the document and restores selection":
    let
      document = newResourceEditorDocument(editorBundle())
      editor = newResourceEditor(document)

    check editor.selectResource(resourceId("editor.root"))
    let inserted = editor.insertViewKind("label")
    check inserted.applied
    check inserted.resourceId == resourceId("label.1")
    check document.resources().view(resourceId("label.1")).kind == "label"
    check document.resources().selectedResourceIds() == @[resourceId("label.1")]
    check editor.previewInstance().findView(resourceId("label.1")).isNil == false
    check editor.hierarchyView().selectedItemIdentifier() == "label.1"

  test "palette groups keep one content root and insert controls into its layout":
    let
      document = newResourceEditorDocument(editorBundle())
      editor = newResourceEditor(document)
      resources = document.resources()
    require editor.selectResource(resourceId("editor.root"))
    let group = editor.insertViewKind("group")
    require group.applied
    let stack = editor.insertViewKind("stackView")
    require stack.applied
    require editor.selectResource(group.resourceId)
    let button = editor.insertViewKind("button")
    require button.applied
    check resources.draftIsValid()
    check resources.view(group.resourceId).children.len == 1
    check resources.view(group.resourceId).children[0].id == stack.resourceId
    check resources.view(stack.resourceId).children[0].id == button.resourceId
    let nativeGroup = Box(editor.previewInstance().view(group.resourceId))
    check nativeGroup.title == "Group"
    check nativeGroup.contentView == editor.previewInstance().view(stack.resourceId)
    check StackView(nativeGroup.contentView).arrangedSubviews.len == 1

  test "hierarchy selection replaces the preview selection ring":
    let
      document = newResourceEditorDocument(editorBundle())
      editor = newResourceEditor(document)
      buttonId = resourceId("editor.button")
      rootId = resourceId("editor.root")
      previewButton = editor.previewInstance().view(buttonId)
      window = editor.newResourceEditorWindow()

    discard window.buildRenders()
    let baseDrawDepth = DynamicAgent(previewButton).methodStack(draw()).len

    check editor.selectResource(buttonId)
    check DynamicAgent(previewButton).methodStack(draw()).len == baseDrawDepth + 1

    let hoverPoint = previewButton.pointToView(initPoint(2, 2), editor.previewSurface())
    let hover = editor.updatePreviewHover(hoverPoint)
    check hover.found
    check hover.resourceId == buttonId
    check DynamicAgent(previewButton).methodStack(draw()).len == baseDrawDepth + 2

    editor.hierarchyView().selectedItemIdentifier = $rootId
    check document.resources().selectedResourceIds() == @[rootId]
    editor.clearPreviewHover()

    check DynamicAgent(previewButton).methodStack(draw()).len == baseDrawDepth

  test "hierarchy inspector exposes layout connections and non-view resources":
    var bundle = editorBundle()
    bundle.layoutGuides =
      @[
        initResourceLayoutGuide(
          resourceId("editor.content"), resourceId("editor.root"), insets(8.0)
        )
      ]
    bundle.layoutConstraints =
      @[
        initResourceLayoutConstraint(
          resourceId("editor.button.width"),
          resourceId("editor.root"),
          resourceLayoutItem(resourceId("editor.button")),
          rlaWidth,
          constant = 120.0'f32,
        )
      ]
    bundle.controllers =
      @[
        initControllerNodeResource(
          resourceId("editor.controller"), resourceId("editor.root")
        )
      ]
    bundle.windows =
      @[
        WindowResource(
          id: resourceId("editor.window"),
          title: resourceText("Editor"),
          controllerId: resourceId("editor.controller"),
          keyBindingTableId: resourceId("editor.keys"),
          themeId: resourceId("editor.theme"),
        )
      ]
    bundle.commands =
      @[
        CommandResource(
          id: resourceId("editor.save"),
          selector: "saveDocument",
          targetKind: rctResponderChain,
        )
      ]
    bundle.menus =
      @[
        MenuResource(
          id: resourceId("editor.menu"),
          title: resourceText("File"),
          items:
            @[
              MenuItemResource(
                id: resourceId("editor.save.item"),
                title: resourceText("Save"),
                commandId: resourceId("editor.save"),
              )
            ],
        )
      ]
    bundle.images =
      @[
        ImageAssetResource(
          id: resourceId("editor.image"),
          sourceKind: risFile,
          path: "data/shadow-button.png",
        )
      ]
    bundle.localizations =
      @[
        LocalizedCatalogResource(
          id: resourceId("editor.localization"),
          locale: "en",
          strings: @[LocalizedStringResource(key: "editor.save", value: "Save")],
        )
      ]
    bundle.keyBindings =
      @[
        KeyBindingTableResource(
          id: resourceId("editor.keys"),
          bindings:
            @[
              KeyBindingResource(
                stroke: KeyStrokeResource(text: "s", modifiers: {rsmShortcut}),
                commandId: resourceId("editor.save"),
              )
            ],
        )
      ]
    bundle.themes = @[ThemeFragmentResource(id: resourceId("editor.theme"))]

    let
      document = newResourceEditorDocument(bundle)
      editor = newResourceEditor(document)
    check document.resources().draftIsValid()
    check editor.hasPreview()
    check editor.hierarchyView().outlineItemIdentifiers().len == 13

    for (id, rowName, expected) in [
      (resourceId("editor.button.width"), "firstAnchor", "rlaWidth"),
      (resourceId("editor.content"), "owningViewId", "editor.root"),
      (resourceId("editor.controller"), "viewId", "editor.root"),
      (resourceId("editor.window"), "controllerId", "editor.controller"),
      (resourceId("editor.save.item"), "commandId", "editor.save"),
      (resourceId("editor.save"), "selector", "saveDocument"),
      (resourceId("editor.image"), "sourceKind", "risFile"),
      (resourceId("editor.localization"), "locale", "en"),
      (resourceId("editor.keys"), "binding[0]", "editor.save"),
      (resourceId("editor.theme"), "rules", "0"),
    ]:
      check editor.selectResource(id)
      let row = editor.propertyRow(rowName)
      check row.isSome
      check expected in row.get().text
      check row.get().descriptor.editable == (
        document.resources().nodePath(id).kind in {
          rnkLayoutConstraint, rnkLayoutGuide, rnkWindow, rnkCommand, rnkImage,
          rnkLocalization,
        }
      )

  test "CBOR document save and revert share undo clean state":
    let path =
      getTempDir() / ("nimkit-resource-editor-" & $getCurrentProcessId() & ".cbor")
    if fileExists(path):
      removeFile(path)
    defer:
      if fileExists(path):
        removeFile(path)

    let
      document = newResourceEditorDocument(editorBundle(), fileUrl = path)
      editor = newResourceEditor(document)
      buttonId = resourceId("editor.button")

    check document.undoManagerFor() == document.resources().undoManager()
    check document.undoManagerFor().isAtCleanState()
    check document.save()
    check fileExists(path)
    check decodeResourceBundle(readFile(path)).loaded
    check document.undoManagerFor().isAtCleanState()
    check not document.isDocumentEdited()

    discard editor.commitPropertyText(buttonId, "title", "Changed")
    check document.isDocumentEdited()
    check document.resources().viewProperty(buttonId, "title").value.stringValue ==
      "Changed"
    check document.revert()
    check document.resources().viewProperty(buttonId, "title").value.stringValue ==
      "Original"
    check Button(editor.previewInstance().view(buttonId)).title() == "Original"
    check document.undoManagerFor().isAtCleanState()
    check not document.isDocumentEdited()

  test "the window owns its editor until close and retired actions do nothing":
    let document = newResourceEditorDocument(editorBundle())
    var weakEditor: BackRef[ResourceEditor]
    var window: Window
    var palette: Button
    block:
      let editor = newResourceEditor(document)
      weakEditor.target = editor
      palette = editor.paletteButton("button")
      window = editor.newResourceEditorWindow()
    let controller = newWindowController(window)
    require not weakEditor.isNil
    check controller.close()
    check weakEditor.isNil
    let revision = document.resources().revision()
    check palette.sendAction()
    check document.resources().revision() == revision
