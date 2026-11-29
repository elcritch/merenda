## Plain accessibility text, validation, roles, and attribute names.

const
  AccessibilityAttributeRole* = "role"
  AccessibilityAttributeSubrole* = "subrole"
  AccessibilityAttributeLabel* = "label"
  AccessibilityAttributeValue* = "value"
  AccessibilityAttributeHelp* = "help"
  AccessibilityAttributeInvalid* = "invalid"
  AccessibilityAttributeValidationError* = "validationError"
  AccessibilityAttributeIdentifier* = "identifier"
  AccessibilityAttributeEnabled* = "enabled"
  AccessibilityAttributeFocused* = "focused"
  AccessibilityAttributeSelected* = "selected"
  AccessibilityAttributeFrame* = "frame"
  AccessibilityAttributeParent* = "parent"
  AccessibilityAttributeChildren* = "children"
  AccessibilityAttributeWindow* = "window"
  AccessibilityAttributeNumberOfCharacters* = "numberOfCharacters"
  AccessibilityAttributeSelectedTextRange* = "selectedTextRange"
  AccessibilityAttributeSelectedTextRanges* = "selectedTextRanges"
  AccessibilityAttributeVisibleCharacterRange* = "visibleCharacterRange"
  AccessibilityAttributeInsertionPoint* = "insertionPoint"
  AccessibilityAttributeInsertionPointLine* = "insertionPointLine"
  AccessibilityParameterizedAttributeAttributedStringForRange* =
    "attributedStringForRange"
  AccessibilityParameterizedAttributeRangeForLine* = "rangeForLine"
  AccessibilityParameterizedAttributeRangeForPosition* = "rangeForPosition"
  AccessibilityParameterizedAttributeBoundsForRange* = "boundsForRange"

  AccessibilityActionPress* = "press"
  AccessibilityActionIncrement* = "increment"
  AccessibilityActionDecrement* = "decrement"
  AccessibilityActionShowMenu* = "showMenu"
  AccessibilityActionExpand* = "expand"
  AccessibilityActionCollapse* = "collapse"
  AccessibilityActionDelete* = "delete"

type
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

  AccessibilityValueKind* = enum
    avNone
    avString
    avBool
    avInt
    avFloat
    avRect
    avView
    avViews
    avTextRange
    avTextRanges
    avRects
    avAttributedString

  AccessibilityValidationResult* = object
    errors*: seq[string]

  AccessibilityTextRange* = object
    location*: Natural
    length*: Natural

  AccessibilityTextAttribute* = object
    name*: string
    value*: string

  AccessibilityTextAttributeRun* = object
    range*: AccessibilityTextRange
    attributes*: seq[AccessibilityTextAttribute]

  AccessibilityAttributedString* = object
    stringValue*: string
    runs*: seq[AccessibilityTextAttributeRun]

func initAccessibilityTextRange*(location, length: int): AccessibilityTextRange =
  AccessibilityTextRange(
    location: max(location, 0).Natural, length: max(length, 0).Natural
  )

func maxIndex*(range: AccessibilityTextRange): int =
  int(range.location) + int(range.length)

func isEmpty*(range: AccessibilityTextRange): bool =
  range.length == 0

func initAccessibilityTextAttribute*(name, value: string): AccessibilityTextAttribute =
  AccessibilityTextAttribute(name: name, value: value)

func initAccessibilityTextAttributeRun*(
    range: AccessibilityTextRange,
    attributes: openArray[AccessibilityTextAttribute] = [],
): AccessibilityTextAttributeRun =
  AccessibilityTextAttributeRun(range: range, attributes: @attributes)

func initAccessibilityAttributedString*(
    stringValue = "", runs: openArray[AccessibilityTextAttributeRun] = []
): AccessibilityAttributedString =
  AccessibilityAttributedString(stringValue: stringValue, runs: @runs)

func passed*(validation: AccessibilityValidationResult): bool =
  validation.errors.len == 0
