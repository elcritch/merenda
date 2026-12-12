import std/[hashes, math, options, os, parseutils, strutils]

import bumpy, chroma
export bumpy
export chroma
import sigils/features

when defined(ios):
  import ./iosfonts

when defined(macosx):
  {.passc: "-Wno-incompatible-function-pointer-types".}

when not defined(nimdoc):
  when not sigilsSigilNameStringEnabled:
    {.error: "NimKit requires -d:sigils.sigNameAsString ".}
  when not sigilsClosuresEnabled:
    {.error: "NimKit requires -d:sigils.closures ".}

when not defined(gcArc) and not defined(gcOrc) and not defined(gcAtomicArc) and
    not defined(nimdoc):
  {.error: "NimKit requires --mm:arc, --mm:orc, or --mm:atomicArc".}

type
  RenderSlotId* = distinct uint64
    ## Stable identity for one independently replaceable part of a view's drawing.

  RenderSlotPosition* = enum
    rspBeforeSubviews
    rspAfterSubviews

  Point* = object
    x*: float32
    y*: float32

  Size* = object
    width*: float32
    height*: float32

  IntrinsicSize* = object
    width*: float32
    height*: float32

  FittingSize* = object
    width*: float32
    height*: float32

  LayoutAxis* = enum
    laHorizontal
    laVertical

  Direction* = enum
    drow
    dcol

  AutoresizingMaskOption* = enum
    cxMinXMargin
    cxWidthSizable
    cxMaxXMargin
    cxMinYMargin
    cxHeightSizable
    cxMaxYMargin

  AutoresizingMask* = set[AutoresizingMaskOption]

  LayoutAttribute* = enum
    atNotAnAttribute = 0
    atLeft = 1
    atRight
    atTop
    atBottom
    atLeading
    atTrailing
    atWidth
    atHeight
    atCenterX
    atCenterY
    atLastBaseline
    atFirstBaseline

  LayoutRelation* = enum
    lrLessThanOrEqual = -1
    lrEqual = 0
    lrGreaterThanOrEqual = 1

  LayoutPriority* = distinct float32

  LayoutLengthKind* = enum
    llPoints
    llEm

  LayoutLength* = object
    kind*: LayoutLengthKind
    value*: float32

  TextAlignment* = enum
    taLeft
    taCenter
    taRight
    taJustified
      ## Stretch inter-word spaces so wrapped lines fill the measure, choosing
      ## breaks for the whole paragraph (Knuth-Plass). Applies as a paragraph
      ## style alignment; view-level layout places justified text at the left.

  ButtonState* = enum
    bsOff
    bsOn
    bsMixed

  WidgetState* = enum
    ssDisabled
    ssHidden
    ssHighlighted
    ssHovered
    ssActive
    ssFocused
    ssFocusVisible
    ssFocusWithin
    ssSelected
    ssOpen
    ssAlternating
    ssPressed
    ssAccent
    ssInvalid

  ButtonType* = enum
    btMomentary
    btToggle
    btCheckBox
    btRadio

  AccessibilityRole* = enum
    arUnknown = "unknown"
    arApplication = "application"
    arWindow = "window"
    arGroup = "group"
    arStaticText = "staticText"
    arButton = "button"
    arCheckBox = "checkBox"
    arRadioButton = "radioButton"
    arTextField = "textField"
    arTextArea = "textArea"
    arList = "list"
    arListItem = "listItem"
    arTable = "table"
    arCell = "cell"
    arOutline = "outline"
    arOutlineRow = "outlineRow"
    arDisclosureButton = "disclosureButton"
    arImage = "image"
    arLink = "link"
    arMenu = "menu"
    arMenuItem = "menuItem"
    arPopupButton = "popupButton"
    arComboBox = "comboBox"
    arSlider = "slider"
    arProgressIndicator = "progressIndicator"
    arScrollArea = "scrollArea"
    arTabGroup = "tabGroup"
    arTab = "tab"
    arSeparator = "separator"

  AccessibilityTrait* = enum
    atButton = "button"
    atImage = "image"
    atLink = "link"
    atHeader = "header"
    atSelected = "selected"
    atFocused = "focused"
    atDisabled = "disabled"
    atAdjustable = "adjustable"
    atEditable = "editable"
    atSelectable = "selectable"
    atModal = "modal"
    atUpdatesFrequently = "updatesFrequently"
    atInvalid = "invalid"

  AccessibilityTraits* = set[AccessibilityTrait]

  AccessibilityNotification* = enum
    anCreated = "created"
    anDestroyed = "destroyed"
    anLayoutChanged = "layoutChanged"
    anFocusedUIElementChanged = "focusedUIElementChanged"
    anValueChanged = "valueChanged"
    anSelectionChanged = "selectionChanged"
    anExpandedChanged = "expandedChanged"
    anLiveRegionChanged = "liveRegionChanged"

  PopupPresentation* = enum
    ppAutomatic ## Use popup windows when available and inline rendering otherwise.
    ppWindow ## Prefer a separate popup window, falling back inline when unavailable.
    ppInline ## Draw the popup inline in the owner window.

  CellHitPolicy* = enum
    chpDefault ## Use normal responder dispatch and bubbling.
    chpSelectRow ## Route tracking to the owning row control.
    chpTrackCell ## Let the hit cell/control handle the mouse event.
    chpSelectAndTrack ## Select the owning row, then let the cell/control track.
    chpIgnore ## Consume the event without row or cell handling.

  FontRole* = enum
    ## User-configurable application font roles.
    frUI ## Proportional text used by interface controls and documents.
    frMonospace ## Fixed-width text used by code-oriented controls.

  FontSlant* = enum
    fsUpright
    fsItalic
    fsOblique

  LanguageTag* = distinct string ## Normalized BCP 47 text-language preference.

const
  AutoMetric* = NaN.float32
  AutoPoint* = Point(x: AutoMetric, y: AutoMetric)
  AutoSize* = Size(width: AutoMetric, height: AutoMetric)
  AutoRect* = Rect(x: AutoMetric, y: AutoMetric, w: AutoMetric, h: AutoMetric)
  LayoutAttributeBaseline* = atLastBaseline
  NoIntrinsicMetric* = -1.0'f32
  NoIntrinsicContentSize* =
    IntrinsicSize(width: NoIntrinsicMetric, height: NoIntrinsicMetric)
  UnconstrainedFittingSize* =
    FittingSize(width: NoIntrinsicMetric, height: NoIntrinsicMetric)
  LayoutPriorityFittingSizeLevel* = LayoutPriority(50.0'f32)
  LayoutPriorityLow* = LayoutPriority(250.0'f32)
  LayoutPriorityHigh* = LayoutPriority(750.0'f32)
  LayoutPriorityRequired* = LayoutPriority(1000.0'f32)
  DefaultFontSize* = when defined(ios): 17.0'f32 else: 13.0'f32
  # Use standalone macOS faces so every FigDraw backend can both shape and
  # rasterize the defaults; Helvetica and Menlo resolve to font collections.
  DefaultFontName* =
    when defined(ios):
      "system-ui"
    elif defined(macosx):
      "SFNS.ttf"
    elif defined(windows):
      "Segoe UI"
    else:
      "Noto Sans"
  DefaultMonospaceFontName* =
    when defined(ios):
      "SFUIMono.ttf"
    elif defined(macosx):
      "SFNSMono.ttf"
    elif defined(windows):
      "Consolas"
    else:
      "Noto Sans Mono"
  NimKitEnvOverridePrefix* = "NIMKIT_"
  NimKitIgnoreEnvOverridesDefine* = "nimkitIgnoreEnvOverrides"
  NimKitFontEnv* = "NIMKIT_FONT"
  MerendaFontEnv* = "MERENDA_FONT"
  FontEnvVars* = [NimKitFontEnv, MerendaFontEnv]
  NimKitMonospaceFontEnv* = "NIMKIT_MONOSPACE_FONT"
  MerendaMonospaceFontEnv* = "MERENDA_MONOSPACE_FONT"
  MonospaceFontEnvVars* = [NimKitMonospaceFontEnv, MerendaMonospaceFontEnv]
  NimKitFontSizeEnv* = "NIMKIT_FONT_SIZE"
  MerendaFontSizeEnv* = "MERENDA_FONT_SIZE"
  FontSizeEnvVars* = [NimKitFontSizeEnv, MerendaFontSizeEnv]

type FontOverride* = object
  envName*: string
  name*: string

type FontSizeOverride* = object
  envName*: string
  size*: float32

func initLanguageTag*(value: string): LanguageTag =
  ## Normalizes a BCP 47 tag or a POSIX locale such as `ja_JP.UTF-8`.
  var normalized = value.strip()
  let encoding = normalized.find('.')
  if encoding >= 0:
    normalized.setLen(encoding)
  let modifier = normalized.find('@')
  if modifier >= 0:
    normalized.setLen(modifier)
  LanguageTag(normalized.replace('_', '-'))

func `$`*(language: LanguageTag): string {.borrow.}
func `==`*(a, b: RenderSlotId): bool {.borrow.}
func hash*(slot: RenderSlotId): Hash {.borrow.}

func initRenderSlotId*(namespace, index: uint32): RenderSlotId =
  ## Combines an application-defined namespace and local index without hashing.
  RenderSlotId((uint64(namespace) shl 32) or uint64(index))

func `==`*(a, b: LanguageTag): bool {.borrow.}
func hash*(language: LanguageTag): Hash {.borrow.}

func isAutomatic*(language: LanguageTag): bool =
  string(language).len == 0

proc defaultLanguageTag*(): LanguageTag =
  ## Returns the first language present in the process locale environment.
  for envName in ["LC_ALL", "LC_MESSAGES", "LANG"]:
    let language = getEnv(envName).initLanguageTag()
    if not language.isAutomatic:
      return language

func `==`*(a, b: LayoutPriority): bool {.borrow.}
func `<`*(a, b: LayoutPriority): bool {.borrow.}
func `<=`*(a, b: LayoutPriority): bool {.borrow.}

func envOverrideAllowed*(envName: string): bool =
  when defined(nimkitIgnoreEnvOverrides):
    not envName.startsWith(NimKitEnvOverridePrefix)
  else:
    true

proc fontOverrideFromEnv*(role = frUI): Option[FontOverride] =
  ## Returns the environment override for one user-configurable font role.
  let envNames =
    case role
    of frUI: FontEnvVars
    of frMonospace: MonospaceFontEnvVars
  for envName in envNames:
    if envOverrideAllowed(envName):
      let value = getEnv(envName).strip()
      if value.len > 0:
        return some(FontOverride(envName: envName, name: value))
  none(FontOverride)

func platformDefaultFontName*(role = frUI): string =
  ## Returns the host platform's default name for a font role, ignoring overrides.
  case role
  of frUI: DefaultFontName
  of frMonospace: DefaultMonospaceFontName

proc defaultFontName*(role = frUI): string =
  ## Returns the environment override or platform default for a font role.
  let override = fontOverrideFromEnv(role)
  if override.isSome:
    override.get().name
  else:
    platformDefaultFontName(role)

proc fontSizeOverrideFromEnv*(): Option[FontSizeOverride] =
  for envName in FontSizeEnvVars:
    if envOverrideAllowed(envName):
      let value = getEnv(envName).strip()
      if value.len > 0:
        let size = value.parseFloat().float32
        if size <= 0.0'f32 or size != size or size > float32.high:
          let message = envName & " must be a finite number greater than zero"
          raise newException(ValueError, message)
        return some(FontSizeOverride(envName: envName, size: size))
  none(FontSizeOverride)

proc defaultFontSize*(): float32 =
  let override = fontSizeOverrideFromEnv()
  if override.isSome:
    return override.get().size
  when defined(ios):
    bodyFontSize()
  else:
    DefaultFontSize

func layoutAxis*(direction: Direction): LayoutAxis =
  case direction
  of dcol: laHorizontal
  of drow: laVertical

func direction*(axis: LayoutAxis): Direction =
  case axis
  of laHorizontal: dcol
  of laVertical: drow

func initLayoutLength*(kind: LayoutLengthKind, value: float32): LayoutLength =
  LayoutLength(kind: kind, value: value)

func points*(value: float32): LayoutLength =
  initLayoutLength(llPoints, value)

func em*(value: float32): LayoutLength =
  initLayoutLength(llEm, value)

proc `'em`*(raw: string): LayoutLength =
  var value: float
  if parseFloat(raw, value) == 0:
    return em(0.0'f32)
  em(value.float32)

proc resolveLayoutLength*(length: LayoutLength, fontSize = defaultFontSize()): float32 =
  case length.kind
  of llPoints:
    length.value
  of llEm:
    length.value * fontSize

func isAutoMetric*(value: float32): bool =
  math.isNaN(value)

func normalizeOptionalMetric(value: float32): float32 =
  if value.isAutoMetric or value < 0.0'f32: NoIntrinsicMetric else: value

func normalizeSizeMetric(value: float32): float32 =
  if value.isAutoMetric:
    AutoMetric
  else:
    max(value, 0.0'f32)

proc initPoint*(x = AutoMetric, y = AutoMetric): Point =
  Point(x: x, y: y)

proc initSize*(width = AutoMetric, height = AutoMetric): Size =
  Size(width: width.normalizeSizeMetric, height: height.normalizeSizeMetric)

func hasAutoMetric*(point: Point): bool =
  point.x.isAutoMetric or point.y.isAutoMetric

func hasAutoMetric*(size: Size): bool =
  size.width.isAutoMetric or size.height.isAutoMetric

func hasAutoMetric*(rect: Rect): bool =
  rect.x.isAutoMetric or rect.y.isAutoMetric or rect.w.isAutoMetric or
    rect.h.isAutoMetric

func hasWidth*(size: Size): bool =
  not size.width.isAutoMetric

func hasHeight*(size: Size): bool =
  not size.height.isAutoMetric

func resolveAutoPoint*(point, fallback: Point): Point =
  initPoint(
    if point.x.isAutoMetric: fallback.x else: point.x,
    if point.y.isAutoMetric: fallback.y else: point.y,
  )

func resolveAutoSize*(size, fallback: Size): Size =
  initSize(
    if size.hasWidth: size.width else: fallback.width,
    if size.hasHeight: size.height else: fallback.height,
  )

func resolveAutoRect*(rect, fallback: Rect): Rect =
  bumpy.rect(
    if rect.x.isAutoMetric: fallback.x else: rect.x,
    if rect.y.isAutoMetric: fallback.y else: rect.y,
    if rect.w.isAutoMetric: fallback.w else: rect.w,
    if rect.h.isAutoMetric: fallback.h else: rect.h,
  )

func initIntrinsicSize*(
    width = NoIntrinsicMetric, height = NoIntrinsicMetric
): IntrinsicSize =
  IntrinsicSize(
    width: width.normalizeOptionalMetric, height: height.normalizeOptionalMetric
  )

func initIntrinsicSize*(size: Size): IntrinsicSize =
  initIntrinsicSize(size.width, size.height)

func initFittingSize*(
    width = NoIntrinsicMetric, height = NoIntrinsicMetric
): FittingSize =
  FittingSize(
    width: width.normalizeOptionalMetric, height: height.normalizeOptionalMetric
  )

func initFittingSize*(size: Size): FittingSize =
  initFittingSize(size.width, size.height)

func hasWidth*(size: IntrinsicSize): bool =
  size.width >= 0.0'f32

func hasHeight*(size: IntrinsicSize): bool =
  size.height >= 0.0'f32

func hasWidth*(size: FittingSize): bool =
  size.width >= 0.0'f32

func hasHeight*(size: FittingSize): bool =
  size.height >= 0.0'f32

func resolveIntrinsicSize*(size: IntrinsicSize, fallback: Size): Size =
  initSize(
    if size.hasWidth: size.width else: fallback.width,
    if size.hasHeight: size.height else: fallback.height,
  )

func constrainSize*(size: Size, fittingSize: FittingSize): Size =
  initSize(
    if fittingSize.hasWidth:
      min(size.width, fittingSize.width)
    else:
      size.width,
    if fittingSize.hasHeight:
      min(size.height, fittingSize.height)
    else:
      size.height,
  )

func initLayoutPriority*(value: float32): LayoutPriority =
  LayoutPriority(max(value, 0.0'f32))

func priorityValue*(priority: LayoutPriority): float32 =
  float32(priority)

func origin*(rect: Rect): Point =
  Point(x: rect.x, y: rect.y)

func `origin=`*(rect: var Rect, origin: Point) =
  rect.x = origin.x
  rect.y = origin.y

func size*(rect: Rect): Size =
  Size(width: rect.w, height: rect.h)

func `size=`*(rect: var Rect, size: Size) =
  rect.w = size.width
  rect.h = size.height

proc rect*(origin: Point, size: Size): Rect =
  bumpy.rect(origin.x, origin.y, size.width, size.height)

proc minX*(rect: Rect): float32 =
  rect.x

proc minY*(rect: Rect): float32 =
  rect.y

proc maxX*(rect: Rect): float32 =
  rect.x + rect.w

proc maxY*(rect: Rect): float32 =
  rect.y + rect.h

proc contains*(rect: Rect, point: Point): bool =
  point.x >= rect.minX and point.y >= rect.minY and point.x < rect.maxX and
    point.y < rect.maxY

proc offset*(point: Point, dx, dy: float32): Point =
  initPoint(point.x + dx, point.y + dy)

proc localPoint*(point: Point, frame: Rect): Point =
  initPoint(point.x - frame.x, point.y - frame.y)

proc isEmpty*(rect: Rect): bool =
  rect.w <= 0.0'f32 or rect.h <= 0.0'f32

proc intersection*(a, b: Rect): Rect =
  let
    x1 = max(a.minX, b.minX)
    y1 = max(a.minY, b.minY)
    x2 = min(a.maxX, b.maxX)
    y2 = min(a.maxY, b.maxY)
  if x2 <= x1 or y2 <= y1:
    return rect(x1, y1, 0.0, 0.0)
  rect(x1, y1, x2 - x1, y2 - y1)

proc union*(a, b: Rect): Rect =
  if a.isEmpty:
    return b
  if b.isEmpty:
    return a
  let
    x1 = min(a.minX, b.minX)
    y1 = min(a.minY, b.minY)
    x2 = max(a.maxX, b.maxX)
    y2 = max(a.maxY, b.maxY)
  rect(x1, y1, x2 - x1, y2 - y1)
