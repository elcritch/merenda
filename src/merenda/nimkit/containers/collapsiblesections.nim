## A titled section whose content folds away under its header.

import std/times

import sigils/core

import ../accessibility/accessibility
import ../app/animations
import ../app/windows
import ../controls/controls
import ../core/[events, selectors, types]
import ../../foundation/backrefs
import ../drawing
import ../themes
from ../view/viewgeometry import applyLayoutFrame
import ../view/views

export views

type
  CollapsibleHeader* = ref object of Control
    ## The clickable title row of a `CollapsibleSection`.
    xTitle: string
    xSection: BackRef[CollapsibleSection]

  CollapsibleBody = ref object of View
    ## Clips the content while it is partly folded away.
    xContentHeight: float32

  ExpansionAnimation = ref object of PropertyAnimation[float32]
    backRefs: BackRefSet[ExpansionAnimation]

  CollapsibleSection* = ref object of View
    backRefs: BackRefSet[CollapsibleSection]
    xHeader: CollapsibleHeader
    xBody: CollapsibleBody
    xContentView: View
    xExpanded: bool
    xExpansion: float32
    xAnimation: BackRef[ExpansionAnimation]

  HeaderStyle = object
    box: ControlBoxStyle
    text: TextStyle
    minSize: Size
    markColor: Color
    markSize, markSpacing: float32
    markTrails, markIsChevron: bool

const
  ExpansionMs = 200
  MarkIconScale = 1.6'f32 ## The arrow fills 10 of its icon's 16 units.

protocol CollapsibleSectionEvents:
  proc expandedDidChange*(section: CollapsibleSection, expanded: bool) {.signal.}
    ## Sent when the section starts to open or close.

protocol CollapsibleExpansionProtocol {.selectorScope: protocol, setterStyle: nim.}:
  property expansion -> float32

proc toggle*(section: CollapsibleSection)
proc setExpanded*(section: CollapsibleSection, expanded: bool, animated = true)

proc section(header: CollapsibleHeader): CollapsibleSection =
  if not header.xSection.isNil:
    result = header.xSection.target

proc sectionStyleContext(section: CollapsibleSection): StyleContext =
  controlStyle(
    srCollapsibleSection,
    section.widgetStateSet(),
    id = section.styleId,
    classes = section.styleClasses,
  )

proc headerStyleContext(header: CollapsibleHeader): StyleContext =
  ## Headers also match the id and classes of their section.
  let section = header.section()
  var
    states = header.widgetStateSet()
    id = header.styleId
    classes = header.styleClasses
  if header.cell().isHighlighted():
    states.incl {ssHighlighted, ssPressed}
  if not section.isNil:
    if id.len == 0:
      id = section.styleId
    classes.add section.styleClasses
  controlStyle(srCollapsibleHeader, states, id = id, classes = classes)

proc resolveSectionStyle(appearance: Appearance, context: StyleContext): BoxStyle =
  appearance.resolveBoxStyle(context)

proc resolveHeaderStyle(appearance: Appearance, context: StyleContext): HeaderStyle =
  let base = appearance.resolveBoxStyle(context)
  HeaderStyle(
    box: base.box,
    text: base.text,
    minSize: base.minSize,
    markColor: appearance.resolveColor(context, StyleMarkColor, base.text.color),
    markSize: appearance.resolveLength(context, StyleIndicatorSize, 10.0'f32),
    markSpacing: appearance.resolveLength(context, StyleIndicatorSpacing, 6.0'f32),
    markTrails:
      appearance.resolveKeyword(context, StyleIndicatorPosition, "leading") == "trailing",
    markIsChevron:
      appearance.resolveKeyword(context, StyleIndicatorShape, "triangle") == "chevron",
  )

proc sectionStyle(section: CollapsibleSection): BoxStyle =
  section.effectiveAppearance().resolveSectionStyle(section.sectionStyleContext())

proc headerStyle(header: CollapsibleHeader): HeaderStyle =
  header.effectiveAppearance().resolveHeaderStyle(header.headerStyleContext())

proc headerSize(header: CollapsibleHeader): Size =
  let
    style = header.headerStyle()
    title = textNaturalSize(header.xTitle, style.text)
  initSize(
    max(
      style.minSize.width,
      style.markSize + style.markSpacing + title.width + style.text.insets.horizontal,
    ),
    max(
      style.minSize.height,
      max(title.height, style.markSize) + style.text.insets.vertical,
    ),
  )

proc contentNaturalSize(section: CollapsibleSection, width = NoIntrinsicMetric): Size =
  ## The content's fitting size, at a content `width` when one is given.
  let content = section.xContentView
  if content.isNil:
    return
  result = content.fittingSize()
  if width >= 0.0'f32 and content.measuresSizeThatFits():
    result.height = content.sizeThatFits(initFittingSize(width = width)).height

proc bodyChrome(style: BoxStyle): float32 =
  ## Height the open body adds around its content.
  style.contentInsets.vertical + max(style.separatorThickness, 0.0'f32)

proc sectionSize(section: CollapsibleSection, width = NoIntrinsicMetric): Size =
  let
    style = section.sectionStyle()
    header = section.xHeader.headerSize()
    border = style.box.borderWidth * 2.0'f32
    padding = style.contentInsets
    contentWidth =
      (if width < 0.0'f32: width
      else: max(width - border - padding.horizontal, 0.0))
    content = section.contentNaturalSize(contentWidth)
  # The width ignores the expansion so that toggling never shifts neighbors sideways.
  initSize(
    max(header.width, content.width + padding.horizontal) + border,
    header.height + border + section.xExpansion * (content.height + style.bodyChrome()),
  )

proc invalidateSection(section: CollapsibleSection) =
  section.invalidateContainerMetrics()
  section.setNeedsLayout()
  section.needsDisplay = true
  section.xHeader.needsDisplay = true

protocol DefaultCollapsibleExpansion of CollapsibleExpansionProtocol:
  method expansion(section: CollapsibleSection): float32 =
    section.xExpansion

  method `expansion=`(section: CollapsibleSection, expansion: float32) =
    let value = clamp(expansion, 0.0'f32, 1.0'f32)
    if section.xExpansion == value:
      return
    section.xExpansion = value
    section.xBody.hidden = value <= 0.0'f32
    section.invalidateSection()

proc stopExpansionAnimation(section: CollapsibleSection) =
  if section.xAnimation.isNil:
    return
  let animation = section.xAnimation.target
  section.xAnimation.clear()
  let owner = section.window()
  if owner of Window:
    discard Window(owner).stopAnimation(animation)
  else:
    animation.stop()

proc animateExpansion(section: CollapsibleSection, target: float32) =
  let
    owner = section.window()
    distance = abs(target - section.xExpansion)
  if not (owner of Window) or distance <= 0.0'f32:
    section.expansion = target
    return
  # A reversed animation only has to cover the part already shown.
  let animation = ExpansionAnimation()
  initPropertyAnimationFields[float32](
    PropertyAnimation[float32](animation),
    DynamicAgent(section),
    `expansion=`(),
    section.xExpansion,
    target,
    duration = initDuration(milliseconds = max(int(ExpansionMs * distance), 1)),
  )
  animation.timing = easeOutTiming()
  section.xAnimation.set(animation, animation.backRefs)
  if not Window(owner).startAnimation(animation):
    section.xAnimation.clear()
    section.expansion = target

proc keepFocusVisible(section: CollapsibleSection) =
  ## Moves focus out of content that is about to fold away.
  let owner = section.window()
  if not (owner of Window):
    return
  let focused = Window(owner).firstResponder()
  if not (focused of View):
    return
  var view = View(focused)
  while not view.isNil and view != section:
    if view == section.xBody:
      discard Window(owner).makeFirstResponder(section.xHeader, focusVisible = false)
      return
    view = view.superview()

proc expanded*(section: CollapsibleSection): bool =
  ## Whether the section is open or opening.
  section.xExpanded

proc setExpanded*(section: CollapsibleSection, expanded: bool, animated = true) =
  ## Opens or closes the section. Sections outside a window change at once.
  if section.xExpanded == expanded:
    return
  if not expanded:
    section.keepFocusVisible()
  section.xExpanded = expanded
  section.setWidgetState(ssOpen, expanded)
  section.xHeader.setWidgetState(ssOpen, expanded)
  section.stopExpansionAnimation()
  let target = (if expanded: 1.0'f32 else: 0.0'f32)
  if animated:
    section.animateExpansion(target)
  else:
    section.expansion = target
  emit section.expandedDidChange(expanded)
  section.xHeader.postAccessibilityNotification(anExpandedChanged)

proc `expanded=`*(section: CollapsibleSection, expanded: bool) =
  section.setExpanded(expanded)

proc toggle*(section: CollapsibleSection) =
  section.setExpanded(not section.xExpanded)

proc header*(section: CollapsibleSection): CollapsibleHeader =
  ## The title row, for example to set a tooltip or disable it.
  section.xHeader

proc title*(section: CollapsibleSection): string =
  section.xHeader.xTitle

proc `title=`*(section: CollapsibleSection, title: string) =
  if section.xHeader.xTitle == title:
    return
  section.xHeader.xTitle = title
  section.invalidateSection()

proc contentView*(section: CollapsibleSection): View =
  section.xContentView

proc `contentView=`*(section: CollapsibleSection, content: View) =
  if section.xContentView == content:
    return
  let previous = section.xContentView
  section.xContentView = content
  if not previous.isNil and previous.superview() == section.xBody:
    previous.removeFromSuperview()
  if not content.isNil:
    content.autoresizingMaskConstraints = false
    section.xBody.addSubview(content)
  section.invalidateSection()

proc layoutSection(section: CollapsibleSection) =
  let
    style = section.sectionStyle()
    border = style.box.borderWidth
    padding = style.contentInsets
    bounds = section.bounds()
    width = max(bounds.size.width - border * 2.0'f32, 0.0'f32)
    headerHeight = min(
      section.xHeader.headerSize().height,
      max(bounds.size.height - border * 2.0'f32, 0.0'f32),
    )
    contentWidth = max(width - padding.horizontal, 0.0'f32)
    chrome = style.bodyChrome()
    available = max(bounds.size.height - border * 2.0'f32 - headerHeight, 0.0'f32)
    natural = section.contentNaturalSize(contentWidth).height + chrome
    # Content keeps its full height while it is being revealed, and shares the
    # section's height once open, so a section can also fill a sidebar.
    full = (if section.xExpansion >= 1.0'f32: available
    else: max(natural, available))
    shown = min(section.xExpansion * full, available)
    top = bounds.origin.y + border + headerHeight + max(style.separatorThickness, 0.0)
  section.xBody.xContentHeight = max(full - chrome, 0.0'f32)
  section.xHeader.applyLayoutFrame(
    rect(bounds.origin.x + border, bounds.origin.y + border, width, headerHeight),
    lfoContainer,
  )
  section.xBody.applyLayoutFrame(
    rect(
      bounds.origin.x + border + padding.left,
      top + padding.top,
      contentWidth,
      max(shown - chrome, 0.0'f32),
    ),
    lfoContainer,
  )
  section.xBody.setNeedsLayout()

protocol DefaultCollapsibleSectionLayout of ViewLayoutProtocol:
  method layoutStyleContext(section: CollapsibleSection): StyleContext =
    section.sectionStyleContext()

  method managesSubviewLayout(section: CollapsibleSection, child: DynamicAgent): bool =
    child == section.xHeader or child == section.xBody

  method layoutIntrinsicContentSize(section: CollapsibleSection): IntrinsicSize =
    initIntrinsicSize(section.sectionSize())

  method layoutSizeThatFits(
      section: CollapsibleSection, proposedSize: FittingSize
  ): Size =
    if proposedSize.hasWidth:
      result = section.sectionSize(proposedSize.width)
    else:
      result = section.sectionSize()
    result = result.constrainSize(proposedSize)

  method layoutSubviews(section: CollapsibleSection) =
    section.layoutSection()

protocol CollapsibleBodyLayout of ViewLayoutProtocol:
  method managesSubviewLayout(body: CollapsibleBody, child: DynamicAgent): bool =
    true

  method layoutSubviews(body: CollapsibleBody) =
    for child in body.subviews():
      child.applyLayoutFrame(
        rect(0.0, 0.0, body.bounds().size.width, body.xContentHeight), lfoContainer
      )

protocol CollapsibleHeaderLayout of ViewLayoutProtocol:
  method layoutStyleContext(header: CollapsibleHeader): StyleContext =
    header.headerStyleContext()

  method layoutIntrinsicContentSize(header: CollapsibleHeader): IntrinsicSize =
    initIntrinsicSize(header.headerSize())

protocol DefaultCollapsibleSectionDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(section: CollapsibleSection): bool =
    true

  method draw(section: CollapsibleSection, context: DrawContext) =
    let
      bounds = section.bounds()
      style = context.appearance.resolveSectionStyle(section.sectionStyleContext())
    if bounds.isEmpty:
      return
    discard context.addRenderRectangle(
      context.renderRectFor(bounds),
      style.box.fill,
      style.box.borderColor,
      style.box.borderWidth,
      style.box.cornerRadius,
      style.box.shadows,
      cornerRadii = style.box.cornerRadii,
    )
    if section.xExpansion > 0.0'f32 and style.separatorThickness > 0.0'f32:
      let header = section.xHeader.frame()
      discard context.addRenderRectangle(
        context.renderRectFor(
          rect(header.minX, header.maxY, header.size.width, style.separatorThickness)
        ),
        fill(style.box.borderColor),
      )

proc addMark(
    context: DrawContext,
    center: Point,
    side, angle: float32,
    chevron: bool,
    color: Color,
) =
  ## Draws an arrow that points right at zero degrees and down at 90.
  let extent = side * MarkIconScale
  context.addSvgMtsdf(
    rect(center.x - extent / 2.0'f32, center.y - extent / 2.0'f32, extent, extent),
    (if chevron: disclosureChevronIcon() else: disclosureTriangleIcon()),
    fill(color),
    rotation = angle,
  )

proc headerBox(
    header: CollapsibleHeader, appearance: Appearance, box: ControlBoxStyle
): ControlBoxStyle =
  ## Follows the corners of a rounded section, which the header fills.
  result = box
  let section = header.section()
  if section.isNil:
    return
  let outer = appearance.resolveSectionStyle(section.sectionStyleContext()).box
  if outer.cornerRadii.isZero:
    return
  result.cornerRadii = outer.cornerRadii.inset(outer.borderWidth)
  result.cornerRadius = max(outer.cornerRadius - outer.borderWidth, 0.0'f32)
  if section.xExpansion > 0.0'f32:
    result.cornerRadii.bottomLeft = 0.0'f32
    result.cornerRadii.bottomRight = 0.0'f32

protocol DefaultCollapsibleHeaderDrawing of ViewDrawingProtocol:
  method draw(header: CollapsibleHeader, context: DrawContext) =
    let bounds = header.bounds()
    if bounds.isEmpty:
      return
    let
      style = context.appearance.resolveHeaderStyle(header.headerStyleContext())
      box = header.headerBox(context.appearance, style.box)
      frame = context.renderRectFor(bounds)
      section = header.section()
      expansion = (if section.isNil: 1.0'f32 else: section.xExpansion)
      insets = style.text.insets
      gutter = style.markSize + style.markSpacing
      markX = (
        if style.markTrails: bounds.maxX - insets.right - style.markSize / 2.0'f32
        else: bounds.minX + insets.left + style.markSize / 2.0'f32
      )
      textRect = rect(
        bounds.minX + insets.left + (if style.markTrails: 0.0'f32 else: gutter),
        bounds.minY,
        max(bounds.size.width - insets.horizontal - gutter, 0.0'f32),
        bounds.size.height,
      )
      quarter = 90.0'f32
      # Beside the title the arrow turns from right to down. At the far end it
      # flips from down to up, as expanders do on Windows and GNOME.
      angle =
        (if style.markTrails: quarter - 180.0'f32 * expansion
        else: quarter * expansion)
    discard context.addRenderRectangle(
      frame,
      box.fill,
      box.borderColor,
      box.borderWidth,
      box.cornerRadius,
      box.shadows,
      cornerRadii = box.cornerRadii,
    )
    context.addMark(
      initPoint(markX, bounds.minY + bounds.size.height / 2.0'f32),
      style.markSize,
      angle,
      style.markIsChevron,
      style.markColor,
    )
    context.addText(
      textRect, clippedText(header.xTitle, textRect.size.width, style.text), style.text
    )
    if header.isFocusVisible:
      context.addFocusRing(frame, box)

proc toggleSection(header: CollapsibleHeader, feedback = false) =
  let section = header.section()
  if section.isNil or not header.isEnabled():
    return
  if feedback:
    header.pulseActivationFeedback()
  section.toggle()
  discard header.sendAction()

protocol DefaultCollapsibleHeaderEvents of ResponderEventProtocol:
  method mouseDown(header: CollapsibleHeader, event: MouseEvent): bool =
    if header.isEnabled() and event.button == mbPrimary:
      header.cancelActivationFeedback()
      header.cell().setHighlighted(true)
      return true

  method mouseDragged(header: CollapsibleHeader, event: MouseEvent): bool =
    if header.isEnabled() and event.button == mbPrimary:
      header.cell().setHighlighted(header.pointInside(event.location))
      return true

  method mouseUp(header: CollapsibleHeader, event: MouseEvent): bool =
    if header.isEnabled() and event.button == mbPrimary:
      let clicked = header.pointInside(event.location)
      header.cell().setHighlighted(false)
      if clicked:
        header.toggleSection()
      return true

protocol DefaultCollapsibleHeaderAction of ButtonActionProtocol:
  method performClick(header: CollapsibleHeader, args: ActionArgs) =
    header.toggleSection(feedback = true)

protocol DefaultCollapsibleHeaderKeyCommands of KeyViewCommandProtocol:
  method insertNewline(header: CollapsibleHeader, args: ActionArgs) =
    header.toggleSection(feedback = true)

protocol DefaultCollapsibleHeaderAccessibility of AccessibilityProtocol:
  method accessibilityRole(header: CollapsibleHeader): AccessibilityRole =
    arDisclosureButton

  method accessibilityLabel(header: CollapsibleHeader): string =
    if header.xAccessibilityLabel.len > 0: header.xAccessibilityLabel else: header.xTitle

  method accessibilityValue(header: CollapsibleHeader): string =
    let section = header.section()
    if not section.isNil and section.xExpanded: "expanded" else: "collapsed"

  method accessibilityTraits(header: CollapsibleHeader): AccessibilityTraits =
    result = header.xAccessibilityTraits + {atButton, atHeader}
    if not header.isEnabled():
      result.incl atDisabled
    if header.focused():
      result.incl atFocused

  method isAccessibilityElement(header: CollapsibleHeader): bool =
    true

  method accessibilityActionNames(header: CollapsibleHeader): seq[string] =
    let section = header.section()
    result = @[AccessibilityActionPress]
    if not section.isNil:
      result.add (
        if section.xExpanded: AccessibilityActionCollapse else: AccessibilityActionExpand
      )

  method accessibilityPerformAction(header: CollapsibleHeader, action: string): bool =
    if action notin header.accessibilityActionNames() or not header.isEnabled():
      return false
    header.toggleSection()
    true

protocol DefaultCollapsibleSectionAccessibility of AccessibilityProtocol:
  method accessibilityRole(section: CollapsibleSection): AccessibilityRole =
    if section.xHasAccessibilityRole: section.xAccessibilityRole else: arGroup

  method accessibilityLabel(section: CollapsibleSection): string =
    if section.xAccessibilityLabel.len > 0:
      section.xAccessibilityLabel
    else:
      section.title

  method isAccessibilityElement(section: CollapsibleSection): bool =
    true

  method accessibilityChildren(section: CollapsibleSection): seq[View] =
    result.add View(section.xHeader)
    let content = section.xContentView
    if section.xExpanded and not content.isNil and not content.isAccessibilityIgnored():
      if content.isAccessibilityElement():
        result.add content
      else:
        result.add content.accessibilityChildren()

protocol CollapsibleBodyLifecycleSlots of ViewLifecycleProtocol:
  proc removeContent(
      section: CollapsibleSection, child: View
  ) {.slotFor: willRemoveSubview.} =
    if child == section.xContentView:
      section.xContentView = nil
      section.invalidateSection()

proc initCollapsibleSectionFields*(
    section: CollapsibleSection,
    title = "",
    content: View = nil,
    expanded = true,
    frame: Rect = AutoRect,
) =
  initViewFields(section, frame)
  section.background = color(0.0, 0.0, 0.0, 0.0)
  section.xExpanded = expanded
  section.xExpansion = (if expanded: 1.0'f32 else: 0.0'f32)
  section.setHuggingPriority(LayoutPriorityHigh, laVertical)

  let header = CollapsibleHeader(xTitle: title)
  initControlFields(header)
  header.focusable = true
  header.xSection.set(section, section.backRefs)
  discard header.withProtocol(CollapsibleHeaderLayout)
  discard header.withProtocol(DefaultCollapsibleHeaderDrawing)
  discard header.withProtocol(DefaultCollapsibleHeaderEvents)
  discard header.withProtocol(DefaultCollapsibleHeaderAction)
  discard header.withProtocol(DefaultCollapsibleHeaderKeyCommands)
  discard header.withProtocol(DefaultCollapsibleHeaderAccessibility)
  section.xHeader = header

  let body = CollapsibleBody()
  initViewFields(body, rect(0.0, 0.0, 0.0, 0.0))
  body.background = color(0.0, 0.0, 0.0, 0.0)
  body.clipsToBounds = true
  body.hidden = not expanded
  discard body.withProtocol(CollapsibleBodyLayout)
  section.xBody = body

  discard section.withProtocol(DefaultCollapsibleExpansion)
  discard section.withProtocol(DefaultCollapsibleSectionLayout)
  discard section.withProtocol(DefaultCollapsibleSectionDrawing)
  discard section.withProtocol(DefaultCollapsibleSectionAccessibility)
  for child in [View(header), body]:
    child.autoresizingMaskConstraints = false
    section.addSubview(child)
  section.setWidgetState(ssOpen, expanded)
  header.setWidgetState(ssOpen, expanded)
  section.observeProtocol(body, CollapsibleBodyLifecycleSlots)
  section.contentView = content
  section.applyInitialFrame(frame)

proc newCollapsibleSection*(
    title = "", content: View = nil, expanded = true, frame: Rect = AutoRect
): CollapsibleSection =
  ## Creates a section with `content` below a header that opens and closes it.
  result = CollapsibleSection()
  initCollapsibleSectionFields(result, title, content, expanded, frame)
