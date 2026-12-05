## Floating sticky notes that Kosmo keeps for each project folder.
##
## Notes float above the workspace on their own FigDraw layer over a blurred,
## translucent backdrop. Each folder's notes live in one JSON file inside
## Kosmo's configuration directory rather than in the project itself.

import std/[json, os, strutils, times]

from figdraw import ZLevel, drawableFilledQuad, toDrawOps, vec2

import ../foundation/atomicfiles
import ../nimkit as nimkit
from ../foundation/mainthreadwork import scheduleMainThreadTimer
from ../nimkit/view/viewgeometry import pointFromView, setFrameFromLayout

const
  StickyDrawLevel* = ZLevel(95)
    ## Above editor content and focus rings, below popups and tooltips.
  StickyFoldSize* = 18.0'f32
  StickyHeaderHeight* = 18.0'f32
  StickyGripSize = 14.0'f32
  StickyCloseBoxSize = 10.0'f32
  StickyTextInset = 8.0'f32
  StickyMinimumWidth* = 96.0'f32
  StickyMinimumHeight* = 72.0'f32
  StickyDefaultWidth* = 220.0'f32
  StickyDefaultHeight* = 180.0'f32
  StickyBlurRadius = 18.0'f32
  StickySaveDelay = initDuration(milliseconds = 400)
  StickyStorageVersion = 1

type
  KosmoStickyNote* = object ## Persisted placement and contents of one note.
    id*: string
    x*, y*, width*, height*: float32
    text*: string

  StickyDragMode = enum
    sdmNone
    sdmMove
    sdmResize
    sdmClose

  KosmoStickyView* = ref object of nimkit.View
    note: KosmoStickyNote
    textView: nimkit.TextView
    board: WeakRef[KosmoStickyBoard]
    dragMode: StickyDragMode
    dragOrigin: nimkit.Point
    dragStartNote: KosmoStickyNote
    order: int

  KosmoStickyBoard* = ref object
    ## The notes for one window, hosted as floating subviews of `host`.
    host: WeakRef[nimkit.View]
    storageDirectory: string
    folder: string
    views: seq[KosmoStickyView]
    nextOrder: int
    nextIdentifier: int
    cancelSave: proc() {.closure, gcsafe.}

# Persistence

func folderDigest(folder: string): string =
  ## FNV-1a, stable across Nim versions so saved notes keep their file name.
  var digest = 0xcbf29ce484222325'u64
  for character in folder:
    digest = (digest xor uint64(ord(character))) * 0x100000001b3'u64
  toHex(digest, 16).toLowerAscii()

func stickyNotesPath*(storageDirectory, folder: string): string =
  ## Return the file that stores `folder`'s notes inside `storageDirectory`.
  if storageDirectory.len == 0 or folder.len == 0:
    return
  var name = folder.lastPathPart()
  for character in name.mitems:
    if character notin {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '-', '_', '.'}:
      character = '_'
  if name.len == 0 or name.startsWith('.'):
    name = "root" & name
  storageDirectory / (name & "-" & folderDigest(folder) & ".json")

proc loadStickyNotes*(path, folder: string): seq[KosmoStickyNote] =
  ## Load the notes stored for `folder`, ignoring missing or unreadable files.
  if path.len == 0 or not fileExists(path):
    return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JObject or root{"folder"}.getStr() != folder:
      return
    for item in root{"notes"}.getElems():
      if item.kind != JObject:
        continue
      result.add KosmoStickyNote(
        id: item{"id"}.getStr(),
        x: item{"x"}.getFloat().float32,
        y: item{"y"}.getFloat().float32,
        width:
          max(item{"width"}.getFloat(StickyDefaultWidth).float32, StickyMinimumWidth),
        height:
          max(item{"height"}.getFloat(StickyDefaultHeight).float32, StickyMinimumHeight),
        text: item{"text"}.getStr(),
      )
  except CatchableError:
    result.setLen(0)

proc saveStickyNotes*(path, folder: string, notes: openArray[KosmoStickyNote]): bool =
  ## Atomically replace `folder`'s notes. An empty board removes its file.
  if path.len == 0:
    return
  try:
    if notes.len == 0:
      if fileExists(path):
        removeFile(path)
      return true
    var items = newJArray()
    for note in notes:
      items.add %*{
        "id": note.id,
        "x": note.x,
        "y": note.y,
        "width": note.width,
        "height": note.height,
        "text": note.text,
      }
    createDir(path.parentDir())
    atomicWriteFile(
      path,
      pretty(%*{"version": StickyStorageVersion, "folder": folder, "notes": items}),
    )
    result = true
  except CatchableError:
    discard

# Geometry

func stickyNote*(view: KosmoStickyView): KosmoStickyNote =
  ## Return the note's current placement and text.
  if not view.isNil:
    result = view.note

func textView*(view: KosmoStickyView): nimkit.TextView =
  ## Return the editable text area of the note.
  if not view.isNil:
    result = view.textView

func closeBoxRect(bounds: nimkit.Rect): nimkit.Rect =
  nimkit.rect(
    bounds.maxX - StickyCloseBoxSize - 5.0'f32,
    (StickyHeaderHeight - StickyCloseBoxSize) * 0.5'f32,
    StickyCloseBoxSize,
    StickyCloseBoxSize,
  )

func resizeGripRect(bounds: nimkit.Rect): nimkit.Rect =
  nimkit.rect(
    bounds.maxX - StickyGripSize,
    bounds.maxY - StickyGripSize,
    StickyGripSize,
    StickyGripSize,
  )

func insideFoldedCorner(point: nimkit.Point): bool =
  ## The folded-away corner shows the workspace, so clicks pass through it.
  point.x + point.y < StickyFoldSize

func clampedStickyFrame*(note: KosmoStickyNote, bounds: nimkit.Rect): nimkit.Rect =
  ## Keep a note fully visible in `bounds` when it fits, else pinned to its top-left.
  let
    width = max(note.width, StickyMinimumWidth)
    height = max(note.height, StickyMinimumHeight)
    x = max(min(note.x, bounds.maxX - width), bounds.minX)
    y = max(min(note.y, bounds.maxY - height), bounds.minY)
  nimkit.rect(x, y, width, height)

# Board

proc host(board: KosmoStickyBoard): nimkit.View =
  if not board.isNil and not board.host.isNil:
    result = board.host[]

proc placeSticky(board: KosmoStickyBoard, view: KosmoStickyView) =
  let host = board.host()
  if host.isNil:
    return
  view.setFrameFromLayout(view.note.clampedStickyFrame(host.bounds()))

proc layoutStickies*(board: KosmoStickyBoard) =
  ## Place every note inside the host's current bounds.
  if board.isNil:
    return
  for view in board.views:
    board.placeSticky(view)

func stickyFolder*(board: KosmoStickyBoard): string =
  ## Return the folder whose notes the board displays.
  if not board.isNil:
    result = board.folder

func stickyViews*(board: KosmoStickyBoard): seq[KosmoStickyView] =
  ## Return the board's note views, back to front.
  if not board.isNil:
    result = board.views

func storagePath(board: KosmoStickyBoard): string =
  stickyNotesPath(board.storageDirectory, board.folder)

proc saveStickies*(board: KosmoStickyBoard): bool {.discardable.} =
  ## Write the board immediately, cancelling any pending debounced save.
  if board.isNil:
    return
  if not board.cancelSave.isNil:
    board.cancelSave()
    board.cancelSave = nil
  var notes: seq[KosmoStickyNote]
  for view in board.views:
    notes.add view.note
  result = saveStickyNotes(board.storagePath(), board.folder, notes)

proc scheduleStickySave(board: KosmoStickyBoard) =
  if board.isNil or board.storagePath().len == 0:
    return
  if not board.cancelSave.isNil:
    board.cancelSave()
  let weakBoard = board.unsafeWeakRef()
  board.cancelSave = scheduleMainThreadTimer(StickySaveDelay) do():
    if not weakBoard.isNil:
      weakBoard[].cancelSave = nil
      discard weakBoard[].saveStickies()

proc bringToFront(board: KosmoStickyBoard, view: KosmoStickyView) =
  let host = board.host()
  if host.isNil or view.order == board.nextOrder - 1:
    return
  view.order = board.nextOrder
  inc board.nextOrder
  host.sortSubviews(
    proc(a, b: nimkit.View): int =
      let
        aOrder =
          if a of KosmoStickyView:
            KosmoStickyView(a).order
          else:
            -1
        bOrder =
          if b of KosmoStickyView:
            KosmoStickyView(b).order
          else:
            -1
      cmp(aOrder, bOrder)
  )
  var ordered: seq[KosmoStickyView]
  for child in host.subviews():
    if child of KosmoStickyView:
      ordered.add KosmoStickyView(child)
  board.views = ordered

proc removeSticky*(board: KosmoStickyBoard, view: KosmoStickyView) =
  ## Delete a note and persist the remaining notes.
  if board.isNil or view.isNil:
    return
  let index = board.views.find(view)
  if index < 0:
    return
  board.views.delete(index)
  view.removeFromSuperview()
  board.scheduleStickySave()

proc stickyTextDidChange(view: KosmoStickyView, sender: nimkit.DynamicAgent) {.slot.} =
  discard sender
  let text = view.textView.stringValue()
  if text == view.note.text:
    return
  view.note.text = text
  if not view.board.isNil:
    view.board[].scheduleStickySave()

proc superviewPoint(view: KosmoStickyView, point: nimkit.Point): nimkit.Point =
  let parent = view.superview()
  if parent.isNil:
    point
  else:
    parent.pointFromView(point, view)

protocol KosmoStickyLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(view: KosmoStickyView) =
    let bounds = view.bounds()
    view.textView.setFrameFromLayout(
      nimkit.rect(
        StickyTextInset,
        StickyHeaderHeight + 4.0'f32,
        max(bounds.size.width - StickyTextInset * 2.0'f32, 0.0'f32),
        max(bounds.size.height - StickyHeaderHeight - 4.0'f32 - StickyGripSize, 0.0'f32),
      )
    )

protocol KosmoStickyHitTesting of nimkit.ViewProtocol:
  method pointInside(view: KosmoStickyView, point: nimkit.Point): bool =
    view.bounds().contains(point) and not point.insideFoldedCorner()

  method hitTestLevel(view: KosmoStickyView, point: nimkit.Point): int =
    discard point
    StickyDrawLevel.int

protocol KosmoStickyDrawing of nimkit.ViewDrawingProtocol:
  method drawLevel(view: KosmoStickyView): ZLevel =
    StickyDrawLevel

  method drawsStyledBackground(view: KosmoStickyView): bool =
    true

  method draw(view: KosmoStickyView, context: nimkit.DrawContext) =
    let bounds = view.bounds()
    if bounds.isEmpty:
      return
    let
      layer = context.renderLayer()
      parent = context.renderParent()
      width = bounds.size.width
      height = bounds.size.height
      fold = StickyFoldSize
      paper = nimkit.color(1.0, 0.93, 0.48, 0.58)
      header = nimkit.color(0.98, 0.86, 0.30, 0.42)
      flap = nimkit.color(0.93, 0.80, 0.30, 0.96)
      edge = nimkit.fill(nimkit.color(0.45, 0.36, 0.05, 0.35))
      ink = nimkit.fill(nimkit.color(0.30, 0.24, 0.04, 0.70))
    # Two blurred panes leave the folded-away corner clear of paper and blur.
    context.addRenderBackdropBlur(
      layer,
      parent,
      context.renderRectFor(nimkit.rect(fold, 0, width - fold, height)),
      nimkit.fill(paper),
      StickyBlurRadius,
    )
    context.addRenderBackdropBlur(
      layer,
      parent,
      context.renderRectFor(nimkit.rect(0, fold, fold, height - fold)),
      nimkit.fill(paper),
      StickyBlurRadius,
    )
    discard context.addRenderRectangle(
      layer,
      parent,
      context.renderRectFor(nimkit.rect(fold, 0, width - fold, StickyHeaderHeight)),
      nimkit.fill(header),
    )
    # The flap is the corner folded down onto the note: its back side, opaque.
    discard context.addRenderDrawable(
      layer,
      parent,
      nimkit.rect(0, 0, fold, fold),
      toDrawOps(
        @[
          drawableFilledQuad(
            [vec2(fold, 0), vec2(fold, fold), vec2(0, fold), vec2(fold / 2, fold / 2)]
          )
        ]
      ),
      nimkit.fill(flap),
    )
    let
      topLeft = nimkit.initPoint(fold, 0.5)
      topRight = nimkit.initPoint(width - 0.5, 0.5)
      bottomRight = nimkit.initPoint(width - 0.5, height - 0.5)
      bottomLeft = nimkit.initPoint(0.5, height - 0.5)
      leftTop = nimkit.initPoint(0.5, fold)
    for (start, stop) in [
      (topLeft, topRight),
      (topRight, bottomRight),
      (bottomRight, bottomLeft),
      (bottomLeft, leftTop),
      (leftTop, topLeft),
    ]:
      discard context.addRenderLine(layer, parent, start, stop, edge, 1.0'f32)
    let close = closeBoxRect(bounds)
    discard context.addRenderLine(
      layer,
      parent,
      nimkit.initPoint(close.minX + 2, close.minY + 2),
      nimkit.initPoint(close.maxX - 2, close.maxY - 2),
      ink,
      1.25'f32,
    )
    discard context.addRenderLine(
      layer,
      parent,
      nimkit.initPoint(close.maxX - 2, close.minY + 2),
      nimkit.initPoint(close.minX + 2, close.maxY - 2),
      ink,
      1.25'f32,
    )
    let grip = resizeGripRect(bounds)
    for offset in [4.0'f32, 8.0'f32]:
      discard context.addRenderLine(
        layer,
        parent,
        nimkit.initPoint(grip.maxX - offset, grip.maxY - 2),
        nimkit.initPoint(grip.maxX - 2, grip.maxY - offset),
        edge,
        1.0'f32,
      )

protocol KosmoStickyEvents of nimkit.ResponderEventProtocol:
  method mouseDown(view: KosmoStickyView, event: nimkit.MouseEvent): bool =
    if event.button != nimkit.mbPrimary:
      return false
    let bounds = view.bounds()
    view.dragMode =
      if closeBoxRect(bounds).contains(event.location):
        sdmClose
      elif resizeGripRect(bounds).contains(event.location):
        sdmResize
      else:
        sdmMove
    view.dragOrigin = view.superviewPoint(event.location)
    view.dragStartNote = view.note
    if not view.board.isNil:
      view.board[].bringToFront(view)
    true

  method mouseDragged(view: KosmoStickyView, event: nimkit.MouseEvent): bool =
    if view.dragMode notin {sdmMove, sdmResize}:
      return view.dragMode == sdmClose
    let
      point = view.superviewPoint(event.location)
      dx = point.x - view.dragOrigin.x
      dy = point.y - view.dragOrigin.y
      start = view.dragStartNote
      host =
        if view.board.isNil:
          nil
        else:
          view.board[].host()
    if view.dragMode == sdmMove:
      # Store the clamped position so the note does not drift on release.
      var moved = start
      moved.x = start.x + dx
      moved.y = start.y + dy
      if not host.isNil:
        let frame = moved.clampedStickyFrame(host.bounds())
        moved.x = frame.origin.x
        moved.y = frame.origin.y
      view.note.x = moved.x
      view.note.y = moved.y
    else:
      view.note.width = max(start.width + dx, StickyMinimumWidth)
      view.note.height = max(start.height + dy, StickyMinimumHeight)
    if not view.board.isNil:
      view.board[].placeSticky(view)
    true

  method mouseUp(view: KosmoStickyView, event: nimkit.MouseEvent): bool =
    let mode = view.dragMode
    view.dragMode = sdmNone
    case mode
    of sdmNone:
      return false
    of sdmClose:
      if closeBoxRect(view.bounds()).contains(event.location) and not view.board.isNil:
        view.board[].removeSticky(view)
    of sdmMove, sdmResize:
      if view.note != view.dragStartNote and not view.board.isNil:
        view.board[].scheduleStickySave()
    true

proc newKosmoStickyView(
    board: KosmoStickyBoard, note: KosmoStickyNote
): KosmoStickyView =
  result = KosmoStickyView(note: note, board: board.unsafeWeakRef())
  result.initViewFields()
  result.background = nimkit.color(0.0, 0.0, 0.0, 0.0)
  result.clipsToBounds = true
  result.accessibilityLabel = "Sticky note"
  result.textView = nimkit.newTextView(note.text)
  result.textView.background = nimkit.color(0.0, 0.0, 0.0, 0.0)
  result.textView.editable = true
  result.textView.textColor = nimkit.color(0.16, 0.13, 0.03, 1.0)
  result.textView.insertionPointColor = nimkit.color(0.16, 0.13, 0.03, 1.0)
  result.textView.accessibilityLabel = "Sticky note text"
  result.addSubview(result.textView)
  result.textView.connect(nimkit.textDidChange, result, stickyTextDidChange)
  discard result.withProtocol(KosmoStickyLayout)
  discard result.withProtocol(KosmoStickyHitTesting)
  discard result.withProtocol(KosmoStickyDrawing)
  discard result.withProtocol(KosmoStickyEvents)

proc attachSticky(board: KosmoStickyBoard, note: KosmoStickyNote): KosmoStickyView =
  let host = board.host()
  if host.isNil:
    return
  result = board.newKosmoStickyView(note)
  result.order = board.nextOrder
  inc board.nextOrder
  board.views.add result
  host.addSubview(result)
  board.placeSticky(result)

proc newStickyIdentifier(board: KosmoStickyBoard): string =
  while true:
    inc board.nextIdentifier
    result = $getTime().toUnix() & "-" & $board.nextIdentifier
    var taken = false
    for view in board.views:
      if view.note.id == result:
        taken = true
    if not taken:
      return

proc showStickyFolder*(board: KosmoStickyBoard, folder: string) =
  ## Replace the displayed notes with those saved for `folder`.
  if board.isNil or board.folder == folder:
    return
  if board.folder.len > 0 and not board.cancelSave.isNil:
    board.saveStickies()
  for view in board.views:
    view.removeFromSuperview()
  board.views.setLen(0)
  board.folder = folder
  for note in loadStickyNotes(board.storagePath(), folder):
    var restored = note
    if restored.id.len == 0:
      restored.id = board.newStickyIdentifier()
    discard board.attachSticky(restored)

proc addSticky*(board: KosmoStickyBoard): KosmoStickyView {.discardable.} =
  ## Add an empty note, cascading from the host's top-left, and focus its text.
  let host = board.host()
  if host.isNil or board.folder.len == 0:
    return
  let step = float32(board.views.len mod 8) * 24.0'f32
  result = board.attachSticky(
    KosmoStickyNote(
      id: board.newStickyIdentifier(),
      x: 72.0'f32 + step,
      y: 56.0'f32 + step,
      width: StickyDefaultWidth,
      height: StickyDefaultHeight,
    )
  )
  board.scheduleStickySave()
  let window = host.window()
  if window of nimkit.Window and not result.isNil:
    discard nimkit.Window(window).makeFirstResponder(result.textView)

proc newKosmoStickyBoard*(
    host: nimkit.View, storageDirectory: string
): KosmoStickyBoard =
  ## Create a board whose notes float over `host` and persist in `storageDirectory`.
  ## An empty `storageDirectory` keeps notes in memory only.
  KosmoStickyBoard(host: host.unsafeWeakRef(), storageDirectory: storageDirectory)

func defaultKosmoStickiesDirectory*(configPath: string): string =
  ## Return the sticky-note directory beside Kosmo's configuration file.
  if configPath.len > 0:
    result = configPath.parentDir() / "stickies"
