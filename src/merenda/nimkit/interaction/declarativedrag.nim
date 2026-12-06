from merenda/nimkit/core/types import AutoRect

type
  DeclarativeDragView*[T] = ref object of DragHost
    xModel: T
    xModels: seq[T]
    xRevision: uint64

  DragViewBuilder*[T] = proc(model: T, environment: DragEnvironment): View {.closure.}
  DragSuccessors*[T] = proc(model: T, elementId: string): seq[T] {.closure.}
  DragCommit*[T] = proc(previous, next: T): bool {.closure.}

proc model*[T](host: DeclarativeDragView[T]): T =
  host.xModel

proc `model=`*[T](host: DeclarativeDragView[T], model: T) =
  ## External edits invalidate any armed or active drag before replacing state.
  host.cancelDrag(animated = false)
  inc host.xRevision
  host.xModel = model
  host.refreshDragView()

proc newDeclarativeDragView*[T](
    model: T,
    build: DragViewBuilder[T],
    successors: DragSuccessors[T],
    commit: DragCommit[T] = nil,
    frame = AutoRect,
    options = initDragOptions(),
    clicked: proc(id: string) {.closure.} = nil,
): DeclarativeDragView[T] =
  ## Models must have value semantics (or immutable referenced data). `build`
  ## returns fresh, effect-free trees with draggable subtrees marked by
  ## `vpDraggable` and identified by `identifier`. `successors` enumerates outcomes;
  ## the unchanged outcome is automatically included. `commit` can reject a
  ## stale proposal and owns undo registration; it is called once per change.
  if build.isNil or successors.isNil:
    raise
      newException(ValueError, "declarative dragging needs a builder and successors")
  result = DeclarativeDragView[T](xModel: model)
  proc buildPreview(host: DragHost, env: DragEnvironment): DragPreview =
    env.captureDragPreview do() -> View:
      build(DeclarativeDragView[T](host).xModel, env)

  proc describePreviews(
      host: DragHost, id: string, env: DragEnvironment
  ): seq[DragPreview] =
    let view = DeclarativeDragView[T](host)
    view.xModels = successors(view.xModel, id)
    for index in 0 ..< view.xModels.len:
      let preview = env.captureDragPreview do() -> View:
        build(view.xModels[index], env)
      result.add preview

  proc commitPreview(host: DragHost, index: int): bool =
    let view = DeclarativeDragView[T](host)
    let next = view.xModels[index]
    if next == view.xModel:
      return false
    let revision = view.xRevision
    if not commit.isNil and not commit(view.xModel, next):
      return false
    if revision != view.xRevision:
      return false
    inc view.xRevision
    view.xModel = next
    true

  proc clearPreviews(host: DragHost) =
    DeclarativeDragView[T](host).xModels.setLen(0)

  result.initDragHostFields(
    frame, options, buildPreview, describePreviews, commitPreview, clearPreviews,
    clicked,
  )
