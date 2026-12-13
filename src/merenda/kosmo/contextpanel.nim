## The collapsible context area above Kosmo's Files and Find tabs.

import sigils/core

import
  merenda/nimkit/[
    accessibility, containers, controls, core, drawing, responder, themes, view,
    viewgeometry,
  ]

const
  KosmoContextPanelHeaderHeight* = 24.0'f32
  KosmoContextPanelHeight* = 216.0'f32
    ## Initial expanded height: approximately twelve compact text lines.

type
  KosmoContextPanel* = ref object of View
    headerButton*: Button
    xExpanded: bool
    xExpandedHeight: float32

  KosmoContextHeaderButton = ref object of Button
    panel: WeakRef[KosmoContextPanel]
    closedTriangle, openTriangle: SvgMtsdfResource

func expanded*(panel: KosmoContextPanel): bool =
  not panel.isNil and panel.xExpanded

func preferredHeight*(panel: KosmoContextPanel): float32 =
  if panel.expanded(): panel.xExpandedHeight else: KosmoContextPanelHeaderHeight

proc syncHeader(panel: KosmoContextPanel) =
  if panel.isNil or panel.headerButton.isNil:
    return
  panel.headerButton.toolTip =
    if panel.expanded(): "Collapse Context" else: "Expand Context"
  panel.headerButton.needsDisplay = true

proc `expanded=`*(panel: KosmoContextPanel, expanded: bool) =
  ## Expand or collapse Context, preserving the most recent expanded height.
  if panel.isNil or panel.xExpanded == expanded:
    return
  let parent = panel.superview()
  if parent of SplitView:
    let splitView = SplitView(parent)
    if splitView.paneIndex(panel) == 0:
      if not expanded:
        panel.xExpandedHeight =
          max(splitView.positionOfDivider(0), KosmoContextPanelHeaderHeight)
        splitView.setPositionOfDivider(0, KosmoContextPanelHeaderHeight)
        splitView.setPaneSizeLimits(
          0,
          minSize = KosmoContextPanelHeaderHeight,
          maxSize = KosmoContextPanelHeaderHeight,
        )
      else:
        splitView.setPaneSizeLimits(0, minSize = KosmoContextPanelHeaderHeight)
        splitView.setPositionOfDivider(0, panel.xExpandedHeight)
  panel.xExpanded = expanded
  panel.syncHeader()
  panel.postAccessibilityNotification(anExpandedChanged)

proc toggleExpanded*(panel: KosmoContextPanel): bool {.discardable.} =
  ## Toggle Context and report whether the panel exists.
  if panel.isNil:
    return
  panel.expanded = not panel.expanded()
  true

proc activateHeader(button: KosmoContextHeaderButton): bool =
  if button.isNil or button.panel.isNil:
    return
  button.panel[].toggleExpanded()

protocol KosmoContextHeaderDrawing of ViewDrawingProtocol:
  method draw(button: KosmoContextHeaderButton, context: DrawContext) =
    if button.panel.isNil:
      return
    let
      bounds = button.bounds()
      states = button.widgetStateSet()
      labelStyle = context.appearance.resolveTextFieldStyle(
        controlStyle(srTextField, states, classes = @[LabelStyleClass])
      ).text
      arrowRect = rect(9, (bounds.size.height - 9) / 2, 9, 9)
      titleRect = rect(24, 0, max(bounds.size.width - 32, 0), bounds.size.height)
      headerStyle = controlStyle(srTableHeader, states)
      background =
        context.appearance.resolveFill(headerStyle, fill(color(0.88, 0.88, 0.89, 1)))
      separator = context.appearance.resolveColor(
        headerStyle, StyleBorderColor, color(0, 0, 0, 0.16)
      )
    var textStyle = labelStyle
    textStyle.fontSize = 11
    textStyle.fontFace = textStyle.boldFontFace
    context.addRectangle(bounds, background)
    context.addRectangle(rect(0, 0, bounds.size.width, 1), fill(color(1, 1, 1, 0.18)))
    context.addRectangle(
      rect(0, max(bounds.size.height - 1, 0), bounds.size.width, 1), fill(separator)
    )
    if button.highlighted():
      context.addRectangle(bounds, fill(color(0, 0, 0, 0.08)))
    context.addSvgMtsdf(
      arrowRect,
      (if button.panel[].expanded(): button.openTriangle else: button.closedTriangle),
      fill(textStyle.color),
    )
    context.addText(titleRect, "Context", textStyle)
    if button.isFocusVisible():
      let buttonStyle = context.appearance.resolveButtonStyle(
        controlStyle(
          srButton, states, id = button.styleId(), classes = button.styleClasses()
        )
      )
      context.addFocusRing(context.renderRectFor(bounds), buttonStyle.box)

protocol KosmoContextHeaderAccessibility of AccessibilityProtocol:
  method accessibilityRole(button: KosmoContextHeaderButton): AccessibilityRole =
    arDisclosureButton

  method accessibilityLabel(button: KosmoContextHeaderButton): string =
    "Context"

  method accessibilityValue(button: KosmoContextHeaderButton): string =
    if not button.panel.isNil and button.panel[].expanded(): "expanded" else: "collapsed"

  method accessibilityActionNames(button: KosmoContextHeaderButton): seq[string] =
    result = @[AccessibilityActionPress]
    if not button.panel.isNil and button.panel[].expanded():
      result.add AccessibilityActionCollapse
    else:
      result.add AccessibilityActionExpand

  method accessibilityPerformAction(
      button: KosmoContextHeaderButton, action: string
  ): bool =
    if action == AccessibilityActionPress:
      return button.activateHeader()
    if button.panel.isNil:
      return
    let expanded = button.panel[].expanded()
    if action == AccessibilityActionExpand and not expanded or
        action == AccessibilityActionCollapse and expanded:
      return button.activateHeader()

protocol KosmoContextPanelLayout of ViewLayoutProtocol:
  method layoutSubviews(panel: KosmoContextPanel) =
    panel.headerButton.setFrameFromLayout(
      rect(0, 0, panel.bounds().size.width, KosmoContextPanelHeaderHeight)
    )

proc newKosmoContextPanel*(): KosmoContextPanel =
  ## Create a collapsed Context panel ready for contextual content.
  result = KosmoContextPanel(xExpandedHeight: KosmoContextPanelHeight)
  result.initViewFields()
  result.identifier = "kosmo.context"
  result.accessibilityLabel = "Context"
  result.clipsToBounds = true

  let header = KosmoContextHeaderButton(panel: result.unsafeWeakRef())
  header.closedTriangle = newSvgMtsdfResource(
    """<svg width="9" height="9" viewBox="0 0 9 9"><path d="M2 0 L8 4.5 L2 9 Z"/></svg>""",
    "kosmo-context-closed",
  )
  header.openTriangle = newSvgMtsdfResource(
    """<svg width="9" height="9" viewBox="0 0 9 9"><path d="M0 2 L9 2 L4.5 8 Z"/></svg>""",
    "kosmo-context-open",
  )
  header.initButtonFields("Context")
  discard header.withProtocol(KosmoContextHeaderDrawing)
  discard header.withProtocol(KosmoContextHeaderAccessibility)
  let weakHeader = header.unsafeWeakRef()
  let toggleAction = actionSelector(sig"kosmo.toggleContext")
  header.action = toggleAction
  header.target = newActionTarget(toggleAction) do(sender: DynamicAgent):
    discard sender
    if not weakHeader.isNil:
      discard weakHeader[].activateHeader()
  header.accessibilityIdentifier = "kosmo.context.header"
  result.headerButton = header
  result.syncHeader()
  result.addSubview(header)
  discard result.withProtocol(KosmoContextPanelLayout)
