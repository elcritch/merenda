## Internal Sigils worker for expensive attributed-text reflow.

import std/[isolation, unicode]

import sigils/[core, threads]
from thetos/box import Box, `[]`, box, isEmpty
import thetos/sharedptr

import figdraw except parseSomePaint

import ../drawing
import ../core/types
import ../../foundation/backgroundworkers
import ../themes
import ./documentrangegeometry
import ./textstorage
import ./textsnapshots
import ./textlayouttypes
import ./texttypes

type
  TextLayoutWorkerResult* = object
    generation*: uint64
    arrangement*: GlyphArrangement
    snapshot*: TextLayoutSnapshot
    snapshotThreadId*: int
    documentRanges*: Box[DocumentRangeIndex]
    partial*: bool
    failed*: bool
    errorMessage*: string

  TextLayoutSnapshotBuilder* = proc(
    arrangement: var GlyphArrangement,
    storage: TextStorage,
    containers: seq[TextContainer],
    style: TextStyle,
    alignment: TextAlignment,
  ): TextLayoutSnapshot {.nimcall.}

  TextLayoutWorker* = ref object of AgentActor
    snapshotBuilder: TextLayoutSnapshotBuilder

proc requestTextLayout*(
  worker: AgentProxy[TextLayoutWorker],
  generation: uint64,
  layoutRect: Rect,
  source: Box[TextLayoutSource],
  style: TextStyle,
  alignment: TextAlignment,
  wraps: bool,
  containers: seq[TextContainer],
  buildSnapshot: bool,
  firstViewportHeight: float32,
  documentRanges: Box[DocumentRangeQueries],
) {.signal.}

proc textLayoutFinished*(
  worker: TextLayoutWorker, layoutResult: SharedPtr[TextLayoutWorkerResult]
) {.signal.}

proc layoutPrefix(
    storage: TextStorage, width, viewportHeight, fontSize: float32
): TextStorage =
  ## Estimate coverage using hard breaks and wrapping. The caller checks the
  ## actual height before publishing. End at a hard break to preserve shaping.
  let
    snapshot = storage.textSnapshot()
    lineCount = max(1, int(viewportHeight / max(fontSize, 1.0'f32)))
    lineLength = max(1, int(width / max(fontSize * 0.5'f32, 1.0'f32)))
    limit = snapshot.runeLength div 2
  var lines, lineRunes: int
  for index, rune in snapshot.sourceRunes():
    if index >= limit:
      break
    if rune == Rune('\n'):
      lines += max(1, (lineRunes + lineLength - 1) div lineLength)
      lineRunes = 0
      if lines >= lineCount:
        return storage.sliceTextStorage(initTextRange(0, index + 1))
    else:
      inc lineRunes

proc requestTextLayout(
    worker: TextLayoutWorker,
    generation: uint64,
    layoutRect: Rect,
    source: Box[TextLayoutSource],
    style: TextStyle,
    alignment: TextAlignment,
    wraps: bool,
    containers: seq[TextContainer],
    buildSnapshot: bool,
    firstViewportHeight: float32,
    documentRanges: Box[DocumentRangeQueries],
) {.slot.} =
  # A shared pool worker can retire after this request. Release its text
  # caches while the worker still owns them.
  defer:
    clearThreadTextCaches()
  var layoutResult = TextLayoutWorkerResult(generation: generation)
  try:
    let storage = newTextLayoutStorage(source[])
    if firstViewportHeight > 0 and wraps and buildSnapshot and
        not worker.snapshotBuilder.isNil and containers.len == 1 and
        containers[0].exclusionPaths.len == 0:
      let prefix =
        storage.layoutPrefix(layoutRect.size.width, firstViewportHeight, style.fontSize)
      if not prefix.isNil:
        var arrangement = textLayout(layoutRect, prefix, style, alignment, wraps)
        var snapshot =
          worker.snapshotBuilder(arrangement, prefix, containers, style, alignment)
        if snapshot.contentSize.height >= firstViewportHeight:
          let geometry =
            if documentRanges.isEmpty:
              default(Box[DocumentRangeIndex])
            else:
              box(buildDocumentRangeIndex(snapshot, documentRanges[], arrangement))
          emit worker.textLayoutFinished(
            newSharedPtr(
              unsafeIsolate(
                TextLayoutWorkerResult(
                  generation: generation,
                  arrangement: move arrangement,
                  snapshot: move snapshot,
                  snapshotThreadId: getThreadId(),
                  documentRanges: geometry,
                  partial: true,
                )
              )
            )
          )
          return
    layoutResult.arrangement = textLayout(layoutRect, storage, style, alignment, wraps)
    if buildSnapshot and not worker.snapshotBuilder.isNil:
      layoutResult.snapshot = worker.snapshotBuilder(
        layoutResult.arrangement, storage, containers, style, alignment
      )
      layoutResult.snapshotThreadId = getThreadId()
      if not documentRanges.isEmpty:
        layoutResult.documentRanges = box(
          buildDocumentRangeIndex(
            layoutResult.snapshot, documentRanges[], layoutResult.arrangement
          )
        )
  except CatchableError as error:
    layoutResult.failed = true
    layoutResult.errorMessage = error.msg
    layoutResult.arrangement = GlyphArrangement()
    layoutResult.snapshot = TextLayoutSnapshot()
  emit worker.textLayoutFinished(newSharedPtr(unsafeIsolate(move layoutResult)))

proc newTextLayoutWorker*(
    snapshotBuilder: TextLayoutSnapshotBuilder
): AgentProxy[TextLayoutWorker] =
  var worker = TextLayoutWorker(snapshotBuilder: snapshotBuilder)
  result = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result, requestTextLayout, result, requestTextLayout)

var textLayoutWorkerLifetime {.used.}: BackgroundWorkerLifetime
