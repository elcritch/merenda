## Types retained by views independently of the theme engine and renderer.
from chroma import Color

type
  ThemeSnapshotStorage* = ref object of RootObj

  ThemeGeneration* = distinct uint64

  Theme* = object
    ## A value handle sharing one immutable snapshot across views and caches.
    storage: ThemeSnapshotStorage

  Appearance* = object
    theme*: Theme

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

func themeWithSnapshot*(snapshot: ThemeSnapshotStorage): Theme =
  Theme(storage: snapshot)

func snapshotStorage*(theme: Theme): ThemeSnapshotStorage =
  theme.storage
