## Types retained by views independently of the theme engine and renderer.
from chroma import Color
from ../core/types import WidgetState

type
  ThemeSnapshotStorage* = ref object of RootObj

  ThemeGeneration* = distinct uint64

  Theme* = object
    ## A value handle sharing one immutable snapshot across views and caches.
    storage: ThemeSnapshotStorage

  Appearance* = object
    theme*: Theme

  StyleKey*[T] = distinct string

  StyleRole* = enum
    srView
    srBox
    srScrollView
    srScroller
    srButton
    srStepper
    srCheckBox
    srRadioButton
    srSwitch
    srSlider
    srProgressIndicator
    srTab
    srTabPanel
    srDocumentTab
    srDocumentTabBar
    srDocumentTabButton
    srTextField
    srTextView
    srMonoTextView
    srComboBox
    srDatePicker
    srComboBoxItem
    srSplitView
    srTableView
    srCascadingView
    srCascadingColumn
    srCascadingScrollView
    srCascadingScroller
    srTableHeader
    srTableHeaderCell
    srRowItem
    srCascadingRowItem
    srTooltip
    srMenuBar
    srMenuBarItem
    srStackView
    srGridView

  StyleContext* = object
    role*: StyleRole
    states*: set[WidgetState]
    id*: string
    classes*: seq[string]

  EdgeInsets* = object
    top*: float32
    left*: float32
    bottom*: float32
    right*: float32

  BoxShadowKind* = enum
    bskDrop
    bskInset

  BoxShadow* = object
    kind*: BoxShadowKind
    color*: Color
    x*: float32
    y*: float32
    blur*: float32
    spread*: float32

  CssLayoutDiagnostic* = object
    ## One runtime constraint rejection in the latest layout or fitting attempt.
    viewId*, property*, message*: string

func initStyleContext*(
    role: StyleRole, states: set[WidgetState] = {}, id = "", classes: seq[string] = @[]
): StyleContext =
  StyleContext(role: role, states: states, id: id, classes: classes)

func controlStyle*(
    role: StyleRole, states: set[WidgetState] = {}, id = "", classes: seq[string] = @[]
): StyleContext =
  initStyleContext(role, states, id, classes)

func themeWithSnapshot*(snapshot: ThemeSnapshotStorage): Theme =
  Theme(storage: snapshot)

func snapshotStorage*(theme: Theme): ThemeSnapshotStorage =
  theme.storage

func styleKey*[T](name: string): StyleKey[T] =
  StyleKey[T](name)

func keyName*[T](key: StyleKey[T]): string =
  string(key)

func initBoxShadow*(
    kind: BoxShadowKind,
    color: Color,
    x = 0.0'f32,
    y = 0.0'f32,
    blur = 0.0'f32,
    spread = 0.0'f32,
): BoxShadow =
  BoxShadow(kind: kind, color: color, x: x, y: y, blur: blur, spread: spread)

func dropShadow*(
    color: Color, x = 0.0'f32, y = 1.0'f32, blur = 3.0'f32, spread = 0.0'f32
): BoxShadow =
  initBoxShadow(bskDrop, color, x, y, blur, spread)

func insetShadow*(
    color: Color, x = 0.0'f32, y = 1.0'f32, blur = 2.0'f32, spread = 0.0'f32
): BoxShadow =
  initBoxShadow(bskInset, color, x, y, blur, spread)

func insets*(top, left, bottom, right: float32): EdgeInsets =
  EdgeInsets(top: top, left: left, bottom: bottom, right: right)

func insets*(vertical, horizontal: float32): EdgeInsets =
  insets(vertical, horizontal, vertical, horizontal)

func insets*(all: float32): EdgeInsets =
  insets(all, all, all, all)

func horizontal*(insets: EdgeInsets): float32 =
  insets.left + insets.right

func vertical*(insets: EdgeInsets): float32 =
  insets.top + insets.bottom
