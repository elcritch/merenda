import std/[hashes, monotimes, options, os, sets, strutils, times, unicode, unittest]

import sigils/core
import sigils/threads
from figdraw import
  GlyphArrangement, len, sameUtf8Runes, sourceRunes, spanColors, utf8RunesFromText, `[]`
from thetos/box import `[]`, box, isEmpty, sameBox
import merenda/foundation/backrefs
import merenda/foundation/mainthreadwork

import merenda/nimkit
import merenda/nimkit/text/[documentrangegeometry, textlayoutworkers]

const TextLayoutEpsilon = 0.01'f32

type
  TextStorageSignalSpy = ref object of DynamicAgent
    willCount: int
    didCount: int
    lastEdit: TextStorageEdit

  TextLayoutSignalSpy = ref object of DynamicAgent
    invalidations: int
    semanticInvalidations: int
    containerChanges: int
    containerInvalidations: int
    completions: int
    geometryChanges: int
    retired: int
    retiredGeneration: uint64
    retiredFailed: bool
    retiredError: string
    lastRanges: seq[TextRange]
    lastInvalidations: seq[TextLayoutInvalidation]
    lastContainers: seq[TextContainer]
    lastContainerIndex: TextContainerIndex
    lastSnapshot: TextLayoutSnapshot

  TextLayoutDelegateSpy = ref object of DynamicAgent
    allowGlyphGeneration: bool
    hyphenate: bool
    shouldGenerateCalls: int
    lineSpacing: float32
    spacingThreadId: int
    paragraphBefore: float32
    paragraphAfter: float32
    completionCount: int
    temporaryRuns: seq[TextAttributeRun]

  LayoutClientSpy = ref object of DynamicAgent
    storage: TextStorage
    container: TextContainer
    alignment: TextAlignment
    invalidations: int
    completions: int
    geometryChanges: int
    contentChanges: int

  ContractBackend = ref object of TextLayoutBackend
    charWidth: float32
    lineHeight: float32
    requests: seq[TextLayoutRequest]

protocol TextStorageSignalSpyEvents from TextStorageSignalSpy:
  includes TextStorageEditingEvents

  proc willEdit(spy: TextStorageSignalSpy, edit: TextStorageEdit) {.slot.} =
    inc spy.willCount
    spy.lastEdit = edit

  proc didEdit(spy: TextStorageSignalSpy, edit: TextStorageEdit) {.slot.} =
    inc spy.didCount
    spy.lastEdit = edit

protocol TextLayoutSignalSpyEvents from TextLayoutSignalSpy:
  includes TextLayoutEvents

  proc backgroundLayoutRetired(
      spy: TextLayoutSignalSpy, generation: uint64, failed: bool, errorMessage: string
  ) {.slot.} =
    inc spy.retired
    spy.retiredGeneration = generation
    spy.retiredFailed = failed
    spy.retiredError = errorMessage

  proc layoutDidInvalidate(spy: TextLayoutSignalSpy, ranges: seq[TextRange]) {.slot.} =
    inc spy.invalidations
    spy.lastRanges = ranges

  proc textLayoutDidInvalidate(
      spy: TextLayoutSignalSpy, invalidations: seq[TextLayoutInvalidation]
  ) {.slot.} =
    inc spy.semanticInvalidations
    spy.lastInvalidations = invalidations

  proc containersDidChange(
      spy: TextLayoutSignalSpy, containers: seq[TextContainer]
  ) {.slot.} =
    inc spy.containerChanges
    spy.lastContainers = containers

  proc containerDidInvalidate(
      spy: TextLayoutSignalSpy, index: TextContainerIndex, container: TextContainer
  ) {.slot.} =
    discard container
    inc spy.containerInvalidations
    spy.lastContainerIndex = index

  proc layoutDidComplete(
      spy: TextLayoutSignalSpy, snapshot: TextLayoutSnapshot
  ) {.slot.} =
    inc spy.completions
    spy.lastSnapshot = snapshot

  proc layoutGeometryDidChange(
      spy: TextLayoutSignalSpy,
      oldUsedRect: Rect,
      oldContentSize: Size,
      snapshot: TextLayoutSnapshot,
  ) {.slot.} =
    discard oldUsedRect
    discard oldContentSize
    inc spy.geometryChanges
    spy.lastSnapshot = snapshot

protocol TextLayoutDelegateSpyProtocol of TextLayoutDelegateProtocol:
  method shouldGenerateGlyphs(
      spy: TextLayoutDelegateSpy, manager: TextLayoutManager, range: TextRange
  ): bool =
    discard manager
    discard range
    inc spy.shouldGenerateCalls
    spy.allowGlyphGeneration

  method lineSpacingAfterGlyph(
      spy: TextLayoutDelegateSpy, manager: TextLayoutManager, glyphIndex: GlyphIndex
  ): float32 =
    discard manager
    discard glyphIndex
    spy.spacingThreadId = getThreadId()
    spy.lineSpacing

  method paragraphSpacingBeforeGlyph(
      spy: TextLayoutDelegateSpy, manager: TextLayoutManager, glyphIndex: GlyphIndex
  ): float32 =
    discard manager
    discard glyphIndex
    spy.paragraphBefore

  method paragraphSpacingAfterGlyph(
      spy: TextLayoutDelegateSpy, manager: TextLayoutManager, glyphIndex: GlyphIndex
  ): float32 =
    discard manager
    discard glyphIndex
    spy.paragraphAfter

  method shouldHyphenateText(
      spy: TextLayoutDelegateSpy,
      manager: TextLayoutManager,
      range: TextRange,
      word: string,
  ): bool =
    discard manager
    discard range
    discard word
    spy.hyphenate

  method layoutDidFinish(
      spy: TextLayoutDelegateSpy,
      manager: TextLayoutManager,
      snapshot: TextLayoutSnapshot,
  ) =
    discard manager
    discard snapshot
    inc spy.completionCount

  method tempAttributesForRange(
      spy: TextLayoutDelegateSpy, manager: TextLayoutManager, range: TextRange
  ): seq[TextAttributeRun] =
    discard manager
    for run in spy.temporaryRuns:
      if int(run.range.location) < range.maxIndex and
          int(range.location) < run.range.maxIndex:
        result.add run

protocol LayoutClientSpyProtocol of TextLayoutClientProtocol:
  method textLayoutStorage(
      spy: LayoutClientSpy, manager: TextLayoutManager
  ): TextStorage =
    discard manager
    spy.storage

  method textLayoutContainer(
      spy: LayoutClientSpy, manager: TextLayoutManager
  ): TextContainer =
    discard manager
    spy.container

  method textLayoutAlignment(
      spy: LayoutClientSpy, manager: TextLayoutManager
  ): TextAlignment =
    discard manager
    spy.alignment

protocol LayoutClientSpyEvents from LayoutClientSpy:
  includes TextLayoutEvents

  proc layoutDidInvalidate(spy: LayoutClientSpy, ranges: seq[TextRange]) {.slot.} =
    discard ranges
    inc spy.invalidations

  proc layoutDidComplete(spy: LayoutClientSpy, snapshot: TextLayoutSnapshot) {.slot.} =
    discard snapshot
    inc spy.completions

  proc layoutGeometryDidChange(
      spy: LayoutClientSpy,
      oldUsedRect: Rect,
      oldContentSize: Size,
      snapshot: TextLayoutSnapshot,
  ) {.slot.} =
    discard oldUsedRect
    discard oldContentSize
    discard snapshot
    inc spy.geometryChanges
    inc spy.contentChanges

func contractLayoutRect(container: TextContainer): Rect =
  container.layoutRect()

func contractContainers(request: TextLayoutRequest): seq[TextContainer] =
  if request.containers.len == 0:
    @[request.container]
  else:
    request.containers

func contractUnionRects(rects: openArray[Rect]): Rect =
  var hasRect = false
  for rect in rects:
    if not hasRect:
      result = rect
      hasRect = true
    else:
      result = result.union(rect)

func contractLineCapacity(container: TextContainer, lineHeight: float32): int =
  if container.maximumNumberOfLines > 0:
    return int(container.maximumNumberOfLines)
  let height = container.contractLayoutRect().size.height
  if height <= 0.0'f32:
    high(int)
  else:
    max(1, int(height / max(lineHeight, 1.0'f32)))

proc mapContractFragmentsToContainers(
    fragments: seq[TextLineFragment],
    containers: openArray[TextContainer],
    lineHeight: float32,
): seq[TextLineFragment] =
  if containers.len == 0:
    return fragments

  var
    containerIndex = 0
    lineInContainer = 0
  for fragment in fragments:
    while containerIndex < containers.len:
      let capacity = containers[containerIndex].contractLineCapacity(lineHeight)
      if lineInContainer < capacity:
        break
      inc containerIndex
      lineInContainer = 0
    if containerIndex >= containers.len:
      break

    let
      layoutRect = containers[containerIndex].contractLayoutRect()
      lineY = layoutRect.origin.y + lineInContainer.float32 * lineHeight
    var mapped = fragment
    mapped.containerIndex = initTextContainerIndex(containerIndex)
    mapped.fragmentRect =
      rect(layoutRect.origin.x, lineY, layoutRect.size.width, lineHeight)
    mapped.usedRect = rect(
      layoutRect.origin.x,
      lineY,
      min(fragment.usedRect.size.width, layoutRect.size.width),
      lineHeight,
    )
    mapped.baseline = lineY + lineHeight * 0.75'f32
    mapped.ascent = lineHeight * 0.75'f32
    mapped.descent = lineHeight * 0.25'f32
    result.add mapped
    inc lineInContainer

proc addContractFragment(
    fragments: var seq[TextLineFragment],
    lineIndex: var int,
    glyphIndex: var int,
    maxUsedWidth: var float32,
    layoutRect: Rect,
    charWidth, lineHeight: float32,
    start, length: int,
    hardBreak, wrapped: bool,
) =
  let
    usedLength =
      if hardBreak and length > 0:
        length - 1
      else:
        length
    lineY = layoutRect.origin.y + lineIndex.float32 * lineHeight
    usedWidth = usedLength.float32 * charWidth
    fragmentRect = rect(layoutRect.origin.x, lineY, layoutRect.size.width, lineHeight)
    usedRect = rect(layoutRect.origin.x, lineY, usedWidth, lineHeight)
  fragments.add TextLineFragment(
    lineIndex: initTextLineIndex(lineIndex),
    containerIndex: initTextContainerIndex(0),
    glyphRange: initGlyphRange(glyphIndex, length),
    textRange: initTextRange(start, length),
    fragmentRect: fragmentRect,
    usedRect: usedRect,
    baseline: lineY + lineHeight * 0.75'f32,
    ascent: lineHeight * 0.75'f32,
    descent: lineHeight * 0.25'f32,
    leading: 0.0'f32,
    hardBreak: hardBreak,
    wrapped: wrapped,
  )
  glyphIndex += length
  maxUsedWidth = max(maxUsedWidth, usedWidth)
  inc lineIndex

proc contractSnapshot(
    backend: ContractBackend, request: TextLayoutRequest
): TextLayoutSnapshot =
  let
    text =
      if request.storage.isNil:
        ""
      else:
        request.storage.stringValue()
    containers = request.contractContainers()
    runes = utf8RunesFromText(text)
    layoutRect = containers[0].contractLayoutRect()
    wraps = request.wraps or containers[0].wrapsText
    maxChars =
      if wraps:
        max(1, int(layoutRect.size.width / max(backend.charWidth, 1.0'f32)))
      else:
        max(runes.len, 1)

  result.textHash = hash(text)
  result.layoutHash = hash(
    text & "|" & $layoutRect.size.width & "|" & $layoutRect.size.height & "|" &
      $containers.len & "|" & $wraps
  )
  result.containers = containers
  for container in containers:
    result.containerRects.add container.contractLayoutRect()
  result.containerRect = result.containerRects.contractUnionRects()
  result.glyphCount = runes.len.Natural

  var
    lineIndex = 0
    glyphIndex = 0
    maxUsedWidth = 0.0'f32
    fragments: seq[TextLineFragment]

  if runes.len == 0:
    addContractFragment(
      fragments,
      lineIndex,
      glyphIndex,
      maxUsedWidth,
      layoutRect,
      backend.charWidth,
      backend.lineHeight,
      0,
      0,
      hardBreak = false,
      wrapped = false,
    )
  else:
    var sourceStart = 0
    while sourceStart < runes.len:
      var lineEnd = sourceStart
      while lineEnd < runes.len and runes[lineEnd] != Rune('\n'):
        inc lineEnd
      let
        hasBreak = lineEnd < runes.len and runes[lineEnd] == Rune('\n')
        contentLength = lineEnd - sourceStart

      if contentLength == 0:
        addContractFragment(
          fragments,
          lineIndex,
          glyphIndex,
          maxUsedWidth,
          layoutRect,
          backend.charWidth,
          backend.lineHeight,
          sourceStart,
          if hasBreak: 1 else: 0,
          hardBreak = hasBreak,
          wrapped = false,
        )
      else:
        var chunkStart = sourceStart
        while chunkStart < lineEnd:
          let
            remaining = lineEnd - chunkStart
            take =
              if wraps:
                min(maxChars, remaining)
              else:
                remaining
            chunkEnd = chunkStart + take
            lastChunk = chunkEnd == lineEnd
            length = take + (if lastChunk and hasBreak: 1 else: 0)
          addContractFragment(
            fragments,
            lineIndex,
            glyphIndex,
            maxUsedWidth,
            layoutRect,
            backend.charWidth,
            backend.lineHeight,
            chunkStart,
            length,
            hardBreak = lastChunk and hasBreak,
            wrapped = wraps and not lastChunk,
          )
          chunkStart = chunkEnd

      if not hasBreak:
        break
      sourceStart = lineEnd + 1
      if sourceStart == runes.len:
        addContractFragment(
          fragments,
          lineIndex,
          glyphIndex,
          maxUsedWidth,
          layoutRect,
          backend.charWidth,
          backend.lineHeight,
          sourceStart,
          0,
          hardBreak = false,
          wrapped = false,
        )
        break

  result.lineFragments =
    fragments.mapContractFragmentsToContainers(containers, backend.lineHeight)

  var hasUsedRect = false
  for fragment in result.lineFragments:
    if not fragment.usedRect.isEmpty:
      if hasUsedRect:
        result.usedRect = result.usedRect.union(fragment.usedRect)
      else:
        result.usedRect = fragment.usedRect
        hasUsedRect = true
  if not hasUsedRect:
    result.usedRect = rect(result.containerRect.origin, initSize(0.0, 0.0))
  var fragmentRect = result.usedRect
  for fragment in result.lineFragments:
    fragmentRect = fragmentRect.union(fragment.fragmentRect)
  result.contentSize = fragmentRect.size

protocol ContractBackendProtocol of TextLayoutBackendProtocol:
  method layoutText(
      backend: ContractBackend, request: TextLayoutRequest
  ): TextLayoutResult =
    backend.requests.add request
    TextLayoutResult(snapshot: backend.contractSnapshot(request))

proc checkClose(actual, expected: float32) =
  check abs(actual - expected) <= TextLayoutEpsilon

proc hasLineStart(snapshot: TextLayoutSnapshot, index: int): bool =
  for fragment in snapshot.lineFragments:
    if int(fragment.textRange.location) == index:
      return true

proc newTextStorageSignalSpy(): TextStorageSignalSpy =
  result = TextStorageSignalSpy()
  discard result.withProto()

proc newTextLayoutSignalSpy(): TextLayoutSignalSpy =
  result = TextLayoutSignalSpy()
  discard result.withProto()

proc newTextLayoutDelegateSpy(): TextLayoutDelegateSpy =
  result = TextLayoutDelegateSpy(allowGlyphGeneration: true)
  discard result.withProtocol(TextLayoutDelegateSpyProtocol)

proc newLayoutClientSpy(
    storage: TextStorage, container: TextContainer, alignment = taLeft
): LayoutClientSpy =
  result = LayoutClientSpy(storage: storage, container: container, alignment: alignment)
  discard result.withProto()
  discard result.withProtocol(LayoutClientSpyProtocol)

proc newContractBackend(charWidth = 10.0'f32, lineHeight = 12.0'f32): ContractBackend =
  result = ContractBackend(charWidth: charWidth, lineHeight: lineHeight)
  discard result.withProtocol(ContractBackendProtocol)

proc testSnapshotBuilder(
    arrangement: var GlyphArrangement,
    storage: TextStorage,
    containers: seq[TextContainer],
    style: TextStyle,
    alignment: TextAlignment,
): TextLayoutSnapshot {.nimcall.} =
  discard arrangement
  discard containers
  discard style
  discard alignment
  let text = storage.stringValue()
  if text == "fail":
    raise newException(ValueError, "")
  result.textHash = hash(text)

proc waitForBackgroundDispatch(manager: TextLayoutManager): bool =
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while not manager.hasInFlightBackgroundLayout() and getMonoTime() < deadline:
    discard drainMainThreadWork()
    if not manager.hasInFlightBackgroundLayout():
      sleep(1)
  manager.hasInFlightBackgroundLayout()

proc waitForBackgroundSnapshot(manager: TextLayoutManager): bool =
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while manager.isBackgroundLayoutPending() and getMonoTime() < deadline:
    discard drainMainThreadWork()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    if manager.isBackgroundLayoutPending():
      sleep(1)
  not manager.isBackgroundLayoutPending()

suite "nimkit text layout":
  test "payload accounting reads existing layouts without scheduling work":
    let
      storage = newTextStorage("payload αβ😀")
      manager = newTextLayoutManager(storage, initTextContainer(initSize(120, 300)))
    check not manager.hasValidLayout()
    var before: TextPayloadEstimate
    before.addTextLayoutPayload(manager)
    check not manager.hasValidLayout()
    check manager.snapshotBuildThreadId() == 0
    let beforeBytes = before.bytes
    before.addTextLayoutPayload(manager)
    check before.bytes == beforeBytes
    check before.incomplete
    discard manager.layoutSnapshot()
    check manager.hasValidLayout()
    var after: TextPayloadEstimate
    after.addTextLayoutPayload(manager)
    check after.bytes > beforeBytes
    let layoutBytes = after.bytes
    after.addTextLayoutPayload(manager)
    check after.bytes == layoutBytes
    # The source exposed by the layout has already been counted by identity.
    after.addUtf8RunesPayload(manager.sourceRunes())
    check after.bytes == layoutBytes

  when defined(merendaTests):
    test "fresh uncached requests receive a terminal result":
      let
        manager = newTextLayoutManager(
          newTextStorage("ready"), initTextContainer(initSize(120, 300))
        )
        spy = newTextLayoutSignalSpy()
      spy.observeProtocol(manager, TextLayoutEvents)
      manager.setBackgroundSnapshotBuilderForTest(testSnapshotBuilder)
      manager.usesBackgroundLayout = true
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      require manager.waitForBackgroundDispatch()
      check manager.hasInFlightBackgroundLayout()
      require manager.waitForBackgroundSnapshot()
      check spy.retired == 1
      check not spy.retiredFailed
      check manager.layoutSnapshot().textHash == hash("ready")

    test "retirement tickets exclude later scheduled and in-flight work":
      let manager = newTextLayoutManager(
        newTextStorage("ticket"), initTextContainer(initSize(120, 300))
      )
      manager.setBackgroundSnapshotBuilderForTest(testSnapshotBuilder)
      manager.usesBackgroundLayout = true
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      let scheduled = manager.retireBackgroundLayoutWork()
      check manager.isBackgroundLayoutRetirementPending(scheduled)
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      discard drainMainThreadWork()
      check not manager.isBackgroundLayoutRetirementPending(scheduled)
      check manager.isBackgroundLayoutPending()
      require manager.waitForBackgroundDispatch()
      let dispatched = manager.retireBackgroundLayoutWork()
      check manager.isBackgroundLayoutRetirementPending(dispatched)
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      let deadline = getMonoTime() + initDuration(seconds = 10)
      while manager.isBackgroundLayoutRetirementPending(dispatched) and
          getMonoTime() < deadline:
        discard drainMainThreadWork()
        discard getCurrentSigilThread().pollAll(NonBlocking)
        sleep(1)
      check not manager.isBackgroundLayoutRetirementPending(dispatched)
      check manager.isBackgroundLayoutPending()
      require manager.waitForBackgroundSnapshot()
      check manager.layoutSnapshot().textHash == hash("ticket")

    test "failed background work retires once and preserves cached layout":
      let
        storage = newTextStorage("initial")
        manager = newTextLayoutManager(storage, initTextContainer(initSize(150, 300)))
        spy = newTextLayoutSignalSpy()
      spy.observeProtocol(manager, TextLayoutEvents)
      manager.setBackgroundSnapshotBuilderForTest(testSnapshotBuilder)
      let cached = manager.layoutSnapshot()
      manager.usesBackgroundLayout = true
      storage.stringValue = "fail"
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      require manager.waitForBackgroundDispatch()
      require manager.waitForBackgroundSnapshot()
      check not manager.hasInFlightBackgroundLayout()
      check spy.retired == 1
      check spy.retiredFailed
      check spy.retiredError == ""
      check manager.layoutSnapshot().textHash == cached.textHash
      discard drainMainThreadWork()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      check spy.retired == 1
      check not manager.isBackgroundLayoutPending()

      let failedGeneration = spy.retiredGeneration
      storage.stringValue = "recovered"
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      require manager.waitForBackgroundDispatch()
      manager.deliverBackgroundLayoutResultForTest(
        TextLayoutWorkerResult(generation: failedGeneration, failed: true)
      )
      check manager.hasInFlightBackgroundLayout()
      check spy.retired == 1
      require manager.waitForBackgroundSnapshot()
      check spy.retired == 2
      check not spy.retiredFailed
      check manager.layoutSnapshot().textHash == hash("recovered")

  test "worker snapshots match synchronous Unicode wrapping and container geometry":
    for source in ["", "αβ\n\nZ\n", repeat("hello κόσμος ", 30) & "\n"]:
      for wraps in [false, true]:
        let containers = @[
          initTextContainer(initSize(120, 60), insets(3), wraps = wraps),
          initTextContainer(
            initSize(120, 4000), insets(3), wraps = wraps, origin = initPoint(150, 0)
          ),
        ]
        let storage = newTextStorage(source)
        let synchronous = newTextLayoutManager(storage, containers[0])
        synchronous.textContainers = containers
        let expected = synchronous.layoutSnapshot()
        let background = newTextLayoutManager(storage, containers[0])
        background.textContainers = containers
        background.usesBackgroundLayout = true
        background.requestBackgroundLayout(allowUncachedLayout = true)
        require background.waitForBackgroundSnapshot()
        let actual = background.layoutSnapshot()
        check background.snapshotBuildThreadId() != 0
        check background.snapshotBuildThreadId() != getThreadId()
        check actual.textHash == expected.textHash
        check actual.layoutHash == expected.layoutHash
        check actual.lineFragments == expected.lineFragments
        check actual.containerRects == expected.containerRects
        check actual.usedRect == expected.usedRect
        check actual.contentSize == expected.contentSize

  test "worker reflow replaces decoration geometry for the current text width":
    let
      source =
        "A paragraph that is wide enough to wrap in a narrow layout.\n".repeat(40)
      storage = newTextStorage(source)
      wide = initTextContainer(initSize(560, 8000), wraps = true)
      narrow = initTextContainer(initSize(160, 8000), wraps = true)
      manager = newTextLayoutManager(storage, wide)
    var ranges: DocumentRangeQueries
    ranges[drkQuote] = @[
      DocumentRange(range: initTextRange(0, source.len)),
      DocumentRange(range: initTextRange(source.len - 30, 25)),
    ]
    manager.setDocumentRangeQueries(box(move ranges))
    manager.usesBackgroundLayout = true
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    require manager.waitForBackgroundSnapshot()
    let previous = manager.documentRangeIndex()
    require not previous.isEmpty
    let previousLast = previous[].geometry[drkQuote][1].lineBounds

    manager.textContainer = narrow
    check manager.documentRangeIndex().sameBox(previous)
    require manager.waitForBackgroundSnapshot()
    let current = manager.documentRangeIndex()
    require not current.isEmpty
    check not current.sameBox(previous)
    check manager.snapshotBuildThreadId() != getThreadId()
    check current[].geometry[drkQuote][1].lineBounds.minY > previousLast.minY
    check previous[].geometry[drkQuote][1].lineBounds == previousLast
    let visible = current[].geometry[drkQuote][1].lineBounds
    check current[].documentRangesInViewport(drkQuote, visible) == @[0, 1]

  test "background layout accepts missing storage":
    let manager =
      newTextLayoutManager(nil, initTextContainer(initSize(120, 200), wraps = true))
    manager.usesBackgroundLayout = true
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    require manager.waitForBackgroundSnapshot()
    let expected = newTextLayoutManager(
        nil, initTextContainer(initSize(120, 200), wraps = true)
      )
      .layoutSnapshot()
    check manager.layoutSnapshot().lineFragments == expected.lineFragments

  test "background reflows use the current attributed source after edits":
    let storage = newTextStorage(repeat("κόσμος text ", 30))
    var emphasis = defaultTextAttributes()
    emphasis.fontSize = 24
    storage.setAttributes(initTextRange(2, 8), emphasis)
    let background = newTextLayoutManager(
      storage, initTextContainer(initSize(180, 4000), wraps = true)
    )
    background.usesBackgroundLayout = true
    background.requestBackgroundLayout(allowUncachedLayout = true)
    require background.waitForBackgroundSnapshot()
    for width in [95.0'f32, 140.0'f32]:
      let container = initTextContainer(initSize(width, 4000), wraps = true)
      background.textContainer = container
      background.requestBackgroundLayout(allowUncachedLayout = true)
      require background.waitForBackgroundSnapshot()
      let expected = newTextLayoutManager(storage, container).layoutSnapshot()
      check background.layoutSnapshot().layoutHash == expected.layoutHash
      check background.layoutSnapshot().lineFragments == expected.lineFragments
    emphasis.fontSize = 32
    storage.setAttributes(initTextRange(2, 8), emphasis)
    background.requestBackgroundLayout(allowUncachedLayout = true)
    require background.waitForBackgroundSnapshot()
    let styledExpected =
      newTextLayoutManager(storage, background.textContainer()).layoutSnapshot()
    check background.layoutSnapshot().layoutHash == styledExpected.layoutHash
    check background.layoutSnapshot().lineFragments == styledExpected.lineFragments
    storage.stringValue = "changed αβγ text"
    background.requestBackgroundLayout(allowUncachedLayout = true)
    require background.waitForBackgroundSnapshot()
    let expected =
      newTextLayoutManager(storage, background.textContainer()).layoutSnapshot()
    check background.layoutSnapshot().textHash == expected.textHash
    check background.layoutSnapshot().lineFragments == expected.lineFragments

  test "background layout keeps snapshot delegate calls on the owning thread":
    let manager = newTextLayoutManager(
      newTextStorage("one\ntwo\n"), initTextContainer(initSize(180, 100), insets(0))
    )
    let delegate = newTextLayoutDelegateSpy()
    manager.delegate = delegate
    manager.usesBackgroundLayout = true
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    require manager.waitForBackgroundSnapshot()
    check manager.snapshotBuildThreadId() == getThreadId()
    check delegate.spacingThreadId == getThreadId()

  test "text view clients receive worker snapshots and reject obsolete reflows":
    let view =
      newTextView("hello κόσμος\n".repeat(100), frame = rect(0, 0, 200, 100))
    let manager = view.layoutManager()
    manager.usesBackgroundLayout = true
    discard manager.layoutSnapshot()
    view.frame = rect(0, 0, 120, 100)
    manager.invalidateLayout()
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    discard drainMainThreadWork()
    discard drainMainThreadWork()
    # The old request is queued, but no worker completion has been delivered.
    view.frame = rect(0, 0, 300, 100)
    manager.invalidateLayout()
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    require manager.waitForBackgroundSnapshot()
    let actual = manager.layoutSnapshot()
    check manager.snapshotBuildThreadId() != getThreadId()
    manager.usesBackgroundLayout = false
    manager.invalidateLayout()
    let expected = manager.layoutSnapshot()
    check actual.lineFragments == expected.lineFragments
    check actual.contentSize == expected.contentSize
    check actual.containerRects == expected.containerRects

  test "large line fragment passes preserve Unicode blank and trailing lines":
    const blockCount = 256
    let storage = newTextStorage(repeat("αβ\n\nZ\n", blockCount))
    let manager = newTextLayoutManager(
      storage, initTextContainer(initSize(900, 100000), insets(0), wraps = false)
    )
    let snapshot = manager.layoutSnapshot()
    var starts = initHashSet[int]()
    for fragment in snapshot.lineFragments:
      let start = int(fragment.textRange.location)
      check start notin starts
      starts.incl start
      check not fragment.wrapped
      if start < storage.len:
        check fragment.hardBreak
    check snapshot.lineFragments.len == blockCount * 3 + 1
    for index in 0 ..< blockCount:
      check index * 6 in starts
      check index * 6 + 3 in starts
      check index * 6 + 4 in starts
    check snapshot.lineFragments[^1].textRange == initTextRange(blockCount * 6, 0)

  test "text storage editing protocol emits mutation signals":
    let
      storage = newTextStorage("Alpha")
      spy = newTextStorageSignalSpy()

    spy.observeProtocol(storage, TextStorageEditingEvents)
    check storage.conformsTo(TextStorageEditDispatchProtocol)

    storage.replace(initTextRange(1, 2), "zz")
    check spy.willCount == 1
    check spy.didCount == 1
    check spy.lastEdit.range == initTextRange(1, 2)
    check spy.lastEdit.replacementLength == 2
    check spy.lastEdit.textDelta == 0
    check spy.lastEdit.kinds == {tseCharacters}

    storage.setAttributes(
      initTextRange(0, 1), defaultTextAttributes(color(1.0, 0.0, 0.0), 13.0)
    )
    check spy.willCount == 2
    check spy.didCount == 2
    check spy.lastEdit.kinds == {tseAttributes}

  test "storage edits invalidate layout through manager slots":
    let
      storage = newTextStorage("Alpha Beta")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(180.0, 80.0), insets(0.0))
      )
      spy = newTextLayoutSignalSpy()

    spy.observeProtocol(manager, TextLayoutEvents)
    check manager.conformsTo(TextLayoutManagerProtocol)
    manager.updateLayout()
    check manager.hasValidLayout()
    check spy.completions == 1

    storage.replace(initTextRange(1, 3), "XYZ")
    check not manager.hasValidLayout()
    check spy.invalidations == 1
    check spy.lastRanges[^1] == initTextRange(1, 3)

    manager.updateLayout()
    check manager.hasValidLayout()
    check spy.completions == 2

  test "color edits preserve cached geometry and coalesce display invalidations":
    let
      storage = newTextStorage("αβγ\nsecond line")
      manager =
        newTextLayoutManager(storage, initTextContainer(initSize(180, 80), insets(0)))
      spy = newTextLayoutSignalSpy()
    spy.observeProtocol(manager, TextLayoutEvents)
    let
      before = manager.layoutSnapshot()
      source = manager.glyphArrangementResource()[].sourceRunes
    manager.usesBackgroundLayout = true
    var attributes = storage.attributesAt(0)
    for index in 0 ..< 128:
      attributes.foregroundColor = color(index.float32 / 128, 0.2, 0.3)
      storage.setAttributes(initTextRange(0, 2), attributes)
      check manager.hasValidLayout()
    manager.updateLayout()
    check not manager.isBackgroundLayoutPending()
    check spy.completions == 1
    check spy.invalidations == 0
    check spy.lastInvalidations.len == 1
    check spy.lastInvalidations[0].kind == tlikDisplay
    check manager.glyphArrangementResource()[].sourceRunes.sameUtf8Runes(source)
    check manager.layoutSnapshot().lineFragments == before.lineFragments

    attributes.fontSize += 4
    storage.setAttributes(initTextRange(0, 2), attributes)
    check not manager.hasValidLayout()
    manager.updateLayout()
    check spy.completions == 2
    attributes.paragraphStyle.lineSpacing += 2
    storage.setAttributes(initTextRange(0, 2), attributes)
    check not manager.hasValidLayout()

  test "color edits keep a pending background layout and use the latest fills":
    let
      storage = newTextStorage("hello κόσμος\n".repeat(100))
      manager =
        newTextLayoutManager(storage, initTextContainer(initSize(180, 100), insets(0)))
    manager.usesBackgroundLayout = true
    discard manager.layoutSnapshot()
    manager.invalidateLayout()
    manager.requestBackgroundLayout(allowUncachedLayout = true)
    discard drainMainThreadWork()
    discard drainMainThreadWork()
    require manager.isBackgroundLayoutPending()
    var attributes = storage.attributesAt(0)
    attributes.foregroundColor = color(0.9, 0.1, 0.2)
    storage.setAttributes(initTextRange(0, 5), attributes)
    check manager.isBackgroundLayoutPending()
    require manager.waitForBackgroundSnapshot()
    check manager.hasValidLayout()
    check manager.snapshotBuildThreadId() != getThreadId()
    let arrangement = manager.glyphArrangement()
    require arrangement.spanColors.len > 0
    check arrangement.spanColors[0].color == attributes.foregroundColor.rgba

  test "batched storage edits invalidate multiple layout managers once":
    let
      storage = newTextStorage("Shared storage")
      managerA = newTextLayoutManager(
        storage, initTextContainer(initSize(180.0, 80.0), insets(0.0))
      )
      managerB = newTextLayoutManager(
        storage, initTextContainer(initSize(120.0, 80.0), insets(0.0))
      )
      spyA = newTextLayoutSignalSpy()
      spyB = newTextLayoutSignalSpy()

    spyA.observeProtocol(managerA, TextLayoutEvents)
    spyB.observeProtocol(managerB, TextLayoutEvents)
    managerA.updateLayout()
    managerB.updateLayout()
    check managerA.hasValidLayout()
    check managerB.hasValidLayout()

    storage.beginEditing()
    storage.replace(initTextRange(0, 6), "Updated")
    storage.setAttributes(
      initTextRange(0, 7), defaultTextAttributes(color(0.4, 0.2, 0.8), 15.0)
    )
    check managerA.hasValidLayout()
    check managerB.hasValidLayout()

    storage.endEditing()
    check not managerA.hasValidLayout()
    check not managerB.hasValidLayout()
    check spyA.invalidations == 1
    check spyB.invalidations == 1
    check spyA.lastRanges[^1] == initTextRange(0, 7)
    check spyB.lastRanges[^1] == initTextRange(0, 7)

  test "figdraw text typesetter implements backend protocol":
    let
      storage = newTextStorage("Backend")
      container = initTextContainer(initSize(160.0, 60.0), insets(2.0))
      style = newTextLayoutManager(storage, container).textStyle()
      backend = newFigDrawTextTypesetter()
      layout = backend.layoutText(
        TextLayoutRequest(
          storage: storage,
          container: container,
          style: style,
          alignment: taLeft,
          wraps: false,
          invalidatedRanges: @[initTextRange(0, storage.len)],
        )
      )

    check backend.conformsTo(TextLayoutBackendProtocol)
    check layout.snapshot.glyphCount > 0
    check layout.snapshot.lineFragments.len > 0
    checkClose(layout.snapshot.containerRect.origin.x, 2.0)

  test "text containers expose padding tracking limits and exclusions":
    let container = initTextContainer(
      initSize(120.0, 60.0),
      insets(2.0, 4.0, 6.0, 8.0),
      wraps = true,
      origin = initPoint(10.0, 20.0),
      lineFragmentPadding = 3.0,
      widthTracksTextView = true,
      heightTracksTextView = true,
      maximumNumberOfLines = 2,
      lineBreakMode = tlbmCharWrapping,
      exclusionPaths = [rect(20.0, 22.0, 20.0, 12.0)],
    )
    let
      layoutRect = container.layoutRect()
      effective = container.effectiveLineFragmentRect(
        rect(layoutRect.origin.x, layoutRect.origin.y, 60.0, 12.0)
      )

    checkClose(layoutRect.origin.x, 17.0)
    checkClose(layoutRect.origin.y, 22.0)
    checkClose(layoutRect.size.width, 102.0)
    checkClose(layoutRect.size.height, 52.0)
    check container.wrapsText
    check container.widthTracksTextView
    check container.heightTracksTextView
    check container.maximumNumberOfLines == 2
    check container.lineBreakMode == tlbmCharWrapping
    checkClose(effective.origin.x, 40.0)
    checkClose(effective.size.width, 37.0)

  test "layout manager replaces and invalidates text containers":
    let
      storage = newTextStorage("Alpha\nBeta\nGamma")
      first = initTextContainer(initSize(120.0, 24.0), insets(0.0))
      second = initTextContainer(
        initSize(120.0, 24.0), insets(0.0), origin = initPoint(150.0, 0.0)
      )
      replacement = initTextContainer(
        initSize(140.0, 24.0), insets(1.0), origin = initPoint(150.0, 0.0)
      )
      backend = newContractBackend()
      manager = newTextLayoutManager(storage, first)
      spy = newTextLayoutSignalSpy()

    manager.textLayoutBackend = backend
    spy.observeProtocol(manager, TextLayoutEvents)
    manager.textContainers = @[first, second]
    check spy.containerChanges == 1
    check spy.containerInvalidations == 2
    check spy.lastContainers.len == 2
    discard manager.layoutSnapshot()

    manager.replaceTextContainer(initTextContainerIndex(1), replacement)
    check spy.containerChanges == 2
    # List replacement invalidates both entries, then explicitly the target.
    check spy.containerInvalidations == 5
    check spy.lastContainerIndex == initTextContainerIndex(1)
    check not manager.hasValidLayout()

    discard manager.layoutSnapshot()
    check backend.requests[^1].containers.len == 2
    check backend.requests[^1].invalidatedContainers[^1] == initTextContainerIndex(1)

  test "backend-free snapshots assign multi-container line indexes":
    let
      storage = newTextStorage("A\nB\nC\nD")
      first =
        initTextContainer(initSize(100.0, 24.0), insets(0.0), maximumNumberOfLines = 1)
      second = initTextContainer(
        initSize(100.0, 48.0),
        insets(0.0),
        origin = initPoint(140.0, 0.0),
        maximumNumberOfLines = 2,
      )
      backend = newContractBackend(charWidth = 10.0, lineHeight = 12.0)
      manager = newTextLayoutManager(storage, first)

    manager.textLayoutBackend = backend
    manager.textContainers = @[first, second]
    let snapshot = manager.layoutSnapshot()

    check backend.requests[^1].containers.len == 2
    check snapshot.containers.len == 2
    check snapshot.containerRects.len == 2
    check snapshot.lineFragments.len == 3
    check snapshot.lineFragments[0].containerIndex == initTextContainerIndex(0)
    check snapshot.lineFragments[1].containerIndex == initTextContainerIndex(1)
    check snapshot.lineFragments[2].containerIndex == initTextContainerIndex(1)
    check snapshot.lineFragments[0].lineIndex.toInt == 0
    check snapshot.lineFragments[1].lineIndex.toInt == 1
    check snapshot.lineFragments[2].lineIndex.toInt == 2

  test "text hit testing reports container indexes":
    let
      first = initTextContainer(initSize(160.0, 80.0), insets(4.0))
      second = initTextContainer(
        initSize(160.0, 80.0), insets(4.0), origin = initPoint(220.0, 0.0)
      )
      manager = newTextLayoutManager(newTextStorage("Alpha Beta"), first)

    manager.textContainers = @[first, second]
    let
      firstHit = manager.textHitTestAtPoint(initPoint(8.0, 8.0))
      secondHit = manager.textHitTestAtPoint(initPoint(224.0, 8.0))

    check firstHit.containerIndex == some(initTextContainerIndex(0))
    check secondHit.containerIndex == some(initTextContainerIndex(1))
    check firstHit.lineIndex.isSome
    check firstHit.textIndex.toInt >= 0

  test "caret hit testing keeps exact hits and glyph ties at regular coordinates":
    let
      storage = newTextStorage("abcdef")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(240.0, 40.0), insets(0.0), wraps = false)
      )
      third = manager.caretRect(3)
      fourth = manager.caretRect(4)
      midY = third.origin.y + third.size.height * 0.5'f32

    check manager.textIndexAtPoint(initPoint(third.origin.x, midY)) == 3
    check manager.textIndexAtPoint(initPoint(fourth.origin.x, midY)) == 4
    check manager.textIndexAtPoint(
      initPoint((third.origin.x + fourth.origin.x) / 2'f32, midY)
    ) == 3

  test "caret hit testing keeps exact hits and glyph ties at large coordinates":
    let
      storage = newTextStorage("abcdef")
      manager = newTextLayoutManager(
        storage,
        initTextContainer(
          initSize(240.0, 40.0),
          insets(0.0),
          wraps = false,
          origin = initPoint(100000.0, 0.0),
        ),
      )
      third = manager.caretRect(3)
      fourth = manager.caretRect(4)
      midY = third.origin.y + third.size.height * 0.5'f32

    check third.origin.x >= 100000.0'f32
    check manager.textIndexAtPoint(initPoint(third.origin.x, midY)) == 3
    check manager.textIndexAtPoint(initPoint(fourth.origin.x, midY)) == 4
    check manager.textIndexAtPoint(
      initPoint((third.origin.x + fourth.origin.x) / 2'f32, midY)
    ) == 3

  test "layout client protocol supplies inputs and observes layout hooks":
    let
      client = newLayoutClientSpy(
        newTextStorage("Client text"),
        initTextContainer(initSize(120.0, 60.0), insets(1.0), wraps = true),
      )
      manager = newTextLayoutManager()

    client.observeProtocol(manager, TextLayoutEvents)
    manager.layoutClient = DynamicAgent(client)
    check client.conformsTo(TextLayoutClientProtocol)

    let snapshot = manager.layoutSnapshot()
    check snapshot.glyphCount > 0
    check client.invalidations == 1
    check client.completions == 1
    check client.geometryChanges == 1
    check client.contentChanges == 1

    client.storage.replace(initTextRange(0, 6), "Updated")
    check not manager.hasValidLayout()
    discard manager.layoutSnapshot()
    check client.invalidations == 2
    check client.completions == 2

  test "a text view does not stay alive through its layout client":
    var weakView: BackRef[Responder]
    var manager: TextLayoutManager
    block:
      let view = newTextView("Editable")
      weakView.target = Responder(view)
      manager = view.layoutManager()
      check manager.layoutClient() == DynamicAgent(view)
    check weakView.isNil
    check manager.layoutClient().isNil

  test "backend-free snapshots preserve empty hard-break wrapped and trailing lines":
    let emptyBackend = newContractBackend()
    let emptyManager = newTextLayoutManager(
      newTextStorage(""),
      initTextContainer(initSize(80.0, 40.0), insets(2.0), wraps = true),
    )
    emptyManager.textLayoutBackend = emptyBackend

    let emptySnapshot = emptyManager.layoutSnapshot()
    check emptyBackend.requests.len == 1
    check emptySnapshot.glyphCount == 0
    check emptySnapshot.containerRect == rect(2.0, 2.0, 76.0, 36.0)
    check emptySnapshot.lineFragments.len == 1
    check emptySnapshot.lineFragments[0].textRange == initTextRange(0, 0)
    check emptySnapshot.lineFragments[0].glyphRange == initGlyphRange(0, 0)

    let
      storage = newTextStorage("A\nBCDE\n")
      backend = newContractBackend(charWidth = 10.0, lineHeight = 12.0)
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(20.0, 80.0), insets(0.0), wraps = true)
      )
    manager.textLayoutBackend = backend

    let snapshot = manager.layoutSnapshot()
    check backend.requests.len == 1
    check snapshot.glyphCount == storage.len.Natural
    check snapshot.lineFragments.len == 4
    check snapshot.lineFragments[0].textRange == initTextRange(0, 2)
    check snapshot.lineFragments[0].hardBreak
    check not snapshot.lineFragments[0].wrapped
    check snapshot.lineFragments[1].textRange == initTextRange(2, 2)
    check snapshot.lineFragments[1].wrapped
    check not snapshot.lineFragments[1].hardBreak
    check snapshot.lineFragments[2].textRange == initTextRange(4, 3)
    check snapshot.lineFragments[2].hardBreak
    check not snapshot.lineFragments[2].wrapped
    check snapshot.lineFragments[3].textRange == initTextRange(storage.len, 0)
    check snapshot.lineFragments[3].glyphRange.isEmpty
    check snapshot.contentSize == initSize(20.0, 48.0)

  test "backend-free layout requests carry text and attribute invalidations":
    let
      storage = newTextStorage("Alpha")
      backend = newContractBackend()
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(120.0, 40.0), insets(0.0))
      )
      spy = newTextLayoutSignalSpy()

    manager.textLayoutBackend = backend
    spy.observeProtocol(manager, TextLayoutEvents)
    discard manager.layoutSnapshot()
    check manager.hasValidLayout()

    storage.replace(initTextRange(1, 2), "ZZ")
    check not manager.hasValidLayout()
    check spy.invalidations == 1
    check spy.lastRanges[^1] == initTextRange(1, 2)
    discard manager.layoutSnapshot()
    check backend.requests[^1].invalidatedRanges[^1] == initTextRange(1, 2)
    check backend.requests[^1].storage.stringValue() == "AZZha"

    storage.setAttributes(
      initTextRange(0, 3), defaultTextAttributes(color(0.8, 0.1, 0.2), 15.0)
    )
    check not manager.hasValidLayout()
    check spy.invalidations == 2
    check spy.lastRanges[^1] == initTextRange(0, 3)
    discard manager.layoutSnapshot()
    check backend.requests[^1].invalidatedRanges[^1] == initTextRange(0, 3)
    check manager.hasValidLayout()

  test "layout snapshot exposes typed glyph and line fragments":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha\nBeta"),
      initTextContainer(initSize(160.0, 80.0), insets(4.0), wraps = false),
    )
    let snapshot = manager.layoutSnapshot()

    check snapshot.textHash != 0
    check snapshot.layoutHash != 0
    check snapshot.glyphCount > 0
    check snapshot.lineFragments.len >= 2
    checkClose(snapshot.containerRect.origin.x, 4.0)
    checkClose(snapshot.containerRect.origin.y, 4.0)

    let first = snapshot.lineFragments[0]
    check first.lineIndex.toInt == 0
    check first.glyphRange.location.toInt >= 0
    check first.glyphRange.maxIndex <= int(snapshot.glyphCount)
    check first.textRange.location == 0
    check first.textRange.length > 0
    check first.hardBreak
    check not first.wrapped
    checkClose(first.fragmentRect.origin.x, snapshot.containerRect.origin.x)
    checkClose(first.fragmentRect.size.width, snapshot.containerRect.size.width)
    check first.usedRect.origin.x >= snapshot.containerRect.origin.x
    check first.baseline > first.fragmentRect.origin.y
    check first.ascent > 0.0
    check first.descent >= 0.0
    check first.leading >= 0.0

    let second = snapshot.lineFragments[1]
    check second.lineIndex.toInt == 1
    check not second.hardBreak
    check not second.wrapped
    check second.textRange.location >= first.textRange.location

    check snapshot.usedRect.size.height > 0.0
    check snapshot.contentSize.height > 0.0

  test "mixed-height lines do not overlap":
    let storage = newTextStorage("Banner\nBody")
    storage.setAttributes(
      initTextRange(0, 6), defaultTextAttributes(color(0.1, 0.2, 0.3), 180.0)
    )
    storage.setAttributes(
      initTextRange(7, 4), defaultTextAttributes(color(0.1, 0.2, 0.3), 14.0)
    )
    let manager = newTextLayoutManager(
      storage, initTextContainer(initSize(720.0, 480.0), wraps = false)
    )
    let fragments = manager.layoutSnapshot().lineFragments

    require fragments.len >= 2
    check fragments[1].fragmentRect.minY >= fragments[0].fragmentRect.maxY

  test "layout snapshot marks wrapped visual lines":
    let manager = newTextLayoutManager(
      newTextStorage("one two three four five six"),
      initTextContainer(initSize(36.0, 160.0), insets(0.0), wraps = true),
    )
    let snapshot = manager.layoutSnapshot()

    var foundWrapped = false
    for fragment in snapshot.lineFragments:
      if fragment.wrapped:
        foundWrapped = true

    check snapshot.lineFragments.len > 1
    check foundWrapped

  test "mixed wrapping and clipping preserve Unicode paragraph geometry":
    let
      first = "α one two three four five six seven eight"
      clipped = "猫 clipped code payload that extends far beyond the viewport"
      last = "😀 nine ten eleven twelve thirteen fourteen"
      storage = newTextStorage(first & "\n" & clipped & "\n" & last)
      clippedStart = first.runeLen + 1
      lastStart = clippedStart + clipped.runeLen + 1
      firstRange = initTextRange(0, first.runeLen)
      clippedRange = initTextRange(clippedStart, clipped.runeLen)
      lastRange = initTextRange(lastStart, last.runeLen)
    var attributes = storage.attributesAt(clippedStart)
    attributes.paragraphStyle.lineBreakMode = tlbmClipping
    storage.setAttributes(clippedRange, attributes)
    let
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(100, 800), insets(0), wraps = true)
      )
      firstRects = manager.selectionRects(firstRange)
      clippedRects = manager.selectionRects(clippedRange)
      lastRects = manager.selectionRects(lastRange)
    check firstRects.len > 1
    require clippedRects.len == 1
    check clippedRects[0].size.width > 100
    check lastRects.len > 1
    for range in [firstRange, clippedRange, lastRange]:
      let glyphs = manager.glyphRangeForTextRange(range)
      let recovered = manager.textRangeForGlyphRange(glyphs)
      check int(recovered.location) <= int(range.location)
      check recovered.maxIndex >= range.maxIndex

  test "wrapped content size follows the visual layout extent":
    let
      storage =
        newTextStorage("one two three four five six seven eight nine ten eleven twelve")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(180.0, 1000.0), wraps = true)
      )
      wide = manager.layoutSnapshot()
      selection = initTextRange(0, storage.len)
      wideRects = manager.selectionRects(selection)
    require wideRects.len > 1
    var changed = manager.selectionRects(selection)
    changed[0] = Rect()
    check manager.selectionRects(selection) == wideRects

    manager.textContainer = initTextContainer(initSize(72.0, 1000.0), wraps = true)
    let narrow = manager.layoutSnapshot()

    check manager.selectionRects(selection).len > wideRects.len
    check narrow.lineFragments.len > wide.lineFragments.len
    check narrow.contentSize.height > wide.contentSize.height
    for snapshot in [wide, narrow]:
      let expectedWidth =
        max(snapshot.containerRect.maxX, snapshot.usedRect.maxX) -
        min(snapshot.containerRect.minX, snapshot.usedRect.minX)
      checkClose(snapshot.contentSize.width, expectedWidth)
    checkClose(
      narrow.contentSize.height,
      narrow.lineFragments[^1].fragmentRect.maxY -
        narrow.lineFragments[0].fragmentRect.minY,
    )

  test "wrapped selections return merged visual line bands":
    let storage = newTextStorage("one two three four five six")
    let manager = newTextLayoutManager(
      storage, initTextContainer(initSize(36.0, 160.0), insets(0.0), wraps = true)
    )
    let
      snapshot = manager.layoutSnapshot()
      selection = manager.selectionRects(initTextRange(0, storage.len))

    check snapshot.lineFragments.len > 1
    check selection.len == snapshot.lineFragments.len
    check selection.len < int(snapshot.glyphCount)
    for index, rect in selection:
      check rect.size.width > 0.0
      check rect.size.height > 0.0
      check rect.origin.y >= snapshot.lineFragments[index].fragmentRect.origin.y

  test "caret positions preserve wrapped visual line indexes":
    let manager = newTextLayoutManager(
      newTextStorage("one two three four five six"),
      initTextContainer(initSize(36.0, 160.0), insets(0.0), wraps = true),
    )
    let
      snapshot = manager.layoutSnapshot()
      lastLine = snapshot.lineFragments[^1]
      positions = manager.caretPositions(int(lastLine.textRange.location))

    var foundLine = false
    for position in positions:
      if position.lineIndex == lastLine.lineIndex:
        foundLine = true
        check position.rect.origin.y >= lastLine.fragmentRect.origin.y
        check position.rect.origin.y <= lastLine.fragmentRect.maxY
    check foundLine

  test "layout snapshot includes an empty visual line for empty text":
    let manager = newTextLayoutManager(
      newTextStorage(""),
      initTextContainer(initSize(120.0, 40.0), insets(2.0), wraps = false),
    )
    let snapshot = manager.layoutSnapshot()

    check snapshot.glyphCount == 0
    check snapshot.lineFragments.len == 1
    check snapshot.lineFragments[0].lineIndex.toInt == 0
    check snapshot.lineFragments[0].glyphRange.isEmpty
    check snapshot.lineFragments[0].textRange.isEmpty
    check snapshot.lineFragments[0].fragmentRect.size.height > 0.0

  test "layout snapshot preserves blank and trailing hard-break lines":
    let manager = newTextLayoutManager(
      newTextStorage("A\n\nB\n"),
      initTextContainer(initSize(120.0, 120.0), insets(0.0), wraps = false),
    )
    let snapshot = manager.layoutSnapshot()

    require snapshot.lineFragments.len == 4
    check snapshot.hasLineStart(0)
    check snapshot.hasLineStart(2)
    check snapshot.hasLineStart(3)
    check snapshot.hasLineStart(5)
    check snapshot.lineFragments[^1].textRange.location == 5
    check snapshot.lineFragments[^1].glyphRange.isEmpty
    for index, start in [0, 2, 3, 5]:
      check snapshot.lineFragments[index].textRange.location == start
      if index > 0:
        check snapshot.lineFragments[index].fragmentRect.minY >=
          snapshot.lineFragments[index - 1].fragmentRect.maxY - TextLayoutEpsilon

  test "container bounds match layout bounds without laying out text":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha\nBeta"),
      initTextContainer(initSize(160.0, 80.0), insets(4.0), wraps = false),
    )

    let bounds = manager.containerBounds()
    check not manager.hasValidLayout()
    check bounds == manager.layoutBounds()
    checkClose(bounds.origin.x, 4.0)
    checkClose(bounds.origin.y, 4.0)

  test "layout lifecycle and scalar queries expose current cached layout":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha\nBeta"),
      initTextContainer(initSize(160.0, 80.0), insets(4.0), wraps = false),
    )

    check not manager.hasValidLayout()
    manager.updateLayout()
    check manager.hasValidLayout()
    check manager.glyphCount() > 0
    check manager.lineCount() >= 2
    checkClose(manager.layoutBounds().origin.x, 4.0)
    checkClose(manager.layoutBounds().origin.y, 4.0)
    check manager.usedRect().size.height > 0.0
    check manager.contentSize().height > 0.0

    manager.invalidateLayout(initTextRange(1, 2))
    check not manager.hasValidLayout()
    discard manager.layoutSnapshot()
    check manager.hasValidLayout()

  test "text and glyph range queries round trip through typed ranges":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha Beta"),
      initTextContainer(initSize(200.0, 60.0), insets(3.0), wraps = false),
    )
    let
      textRange = initTextRange(1, 4)
      glyphRange = manager.glyphRangeForTextRange(textRange)
      roundTrip = manager.textRangeForGlyphRange(glyphRange)
      emptyEnd = manager.glyphRangeForTextRange(initTextRange(20, 0))

    check not glyphRange.isEmpty
    check glyphRange.location.toInt >= 0
    check glyphRange.maxIndex <= int(manager.glyphCount())
    check int(roundTrip.location) <= int(textRange.location)
    check roundTrip.maxIndex >= textRange.maxIndex
    check manager.textRangeForGlyphRange(emptyEnd).location == 10
    check manager.textRangeForGlyphRange(emptyEnd).isEmpty

  test "point queries return glyph, text range, and insertion index":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha Beta"),
      initTextContainer(initSize(200.0, 60.0), insets(5.0), wraps = false),
    )
    let
      rect = manager.characterRect(2)
      point = initPoint(rect.origin.x + rect.size.width * 0.5, rect.origin.y + 1.0)
      glyphIndex = manager.glyphIndexAtPoint(point)
      textRange = manager.textRangeAtPoint(point)

    check glyphIndex.isSome
    check glyphIndex.get().toInt >= 0
    check int(textRange.location) <= 2
    check textRange.maxIndex > 2
    check manager.textIndexAtPoint(point) >= 0

  test "visual line fragment queries cover indexes and ranges":
    let manager = newTextLayoutManager(
      newTextStorage("one two three four five six"),
      initTextContainer(initSize(36.0, 160.0), insets(0.0), wraps = true),
    )
    let
      fragments = manager.lineFragments()
      firstLine = manager.lineFragment(0)
      textLine = manager.lineFragmentForTextIndex(0)
      glyphLine = manager.lineFragmentForGlyphIndex(0)
      textRangeLines = manager.lineFragmentsForTextRange(initTextRange(0, 12))
      lineRange = manager.lineRangeForTextRange(initTextRange(0, 12))

    check fragments.len > 1
    check firstLine.isSome
    check firstLine.get().lineIndex.toInt == 0
    check textLine.isSome
    check textLine.get().lineIndex.toInt == 0
    check glyphLine.isSome
    check glyphLine.get().lineIndex.toInt == 0
    check textRangeLines.len >= 1
    check lineRange.location.toInt == 0
    check lineRange.length >= 1
    check manager.lineFragment(999).isNone

    var iterated = 0
    for fragment in manager.lineFragmentItems():
      check fragment.lineIndex.toInt == iterated
      inc iterated
    check iterated == fragments.len

  test "geometry queries expose caret, selection, and glyph bounds":
    let manager = newTextLayoutManager(
      newTextStorage("Alpha Beta"),
      initTextContainer(initSize(220.0, 80.0), insets(6.0), wraps = false),
    )
    let
      caret = manager.caretRect(2)
      positions = manager.caretPositions(2)
      selection = manager.selectionRects(initTextRange(1, 4))
      firstRect = manager.firstRectForTextRange(initTextRange(1, 4))
      emptyFirstRect = manager.firstRectForTextRange(initTextRange(2, 0))
      textBounds = manager.textRangeBounds(initTextRange(1, 4))
      glyphBounds =
        manager.boundsForGlyphRange(manager.glyphRangeForTextRange(initTextRange(1, 4)))

    check caret.size.height > 0.0
    check positions.len > 0
    check positions[0].textIndex.toInt == 2
    check positions[0].rect.origin.x >= manager.layoutBounds().origin.x
    check selection.len > 0
    check not firstRect.isEmpty
    check not emptyFirstRect.isEmpty
    check not textBounds.isEmpty
    check not glyphBounds.isEmpty

  test "glyph generation exposes mappings properties and bounding queries":
    let manager = newTextLayoutManager(
      newTextStorage("A B\nC"),
      initTextContainer(initSize(220.0, 100.0), insets(4.0), wraps = false),
    )
    let
      glyphs = manager.generatedGlyphsForTextRange(initTextRange(0, 5))
      spaceGlyph = manager.glyphIndexForTextIndex(1)
      newlineGlyph = manager.glyphIndexForTextIndex(3)
      firstGlyph = manager.glyphInfo(0)
      firstBounds = manager.boundingRectForGlyphRange(initGlyphRange(0, 1))
      hitRange = manager.glyphRangeForBoundingRect(firstBounds)
      lineRect = manager.lineFragmentRectForGlyphAtIndex(0)
      usedLineRect = manager.usedRectForLineFragmentAtIndex(0)
      extra = manager.extraLineFragment()

    check manager.sourceRunes() == utf8RunesFromText("A B\nC")
    check glyphs.len == int(manager.numberOfGlyphs())
    check firstGlyph.isSome
    check firstGlyph.get().textRange == initTextRange(0, 1)
    check firstGlyph.get().bounds == firstBounds
    check spaceGlyph.isSome
    check gpElastic in manager.glyphProperties(spaceGlyph.get())
    if newlineGlyph.isSome:
      check gpControl in manager.glyphProperties(newlineGlyph.get())
    else:
      let newlineLine = manager.lineFragmentForTextIndex(3)
      check newlineLine.isSome
      check newlineLine.get().hardBreak
    check manager.textIndexForGlyphIndex(0).toInt == 0
    check manager.characterIndexForGlyphIndex(0).toInt == 0
    check manager.glyphIndexForCharacterIndex(0).isSome
    check hitRange.length >= 1
    check lineRect.size.height > 0.0
    check usedLineRect.size.height > 0.0
    check extra.fragmentRect.size.height > 0.0
    check manager.extraLineFragmentRect() == extra.fragmentRect
    check manager.extraLineFragmentUsedRect() == extra.usedRect

    manager.setGlyphProperties(initGlyphRange(0, 1), {gpAttachment})
    check manager.glyphProperties(initGlyphIndex(0)) == {gpAttachment}
    check manager.glyphPropertyRuns().len == 1
    manager.removeGlyphProperties(initGlyphRange(0, 1))
    check manager.glyphPropertyRuns().len == 0

  test "glyph properties use current text during deferred edits":
    let
      storage = newTextStorage(" a")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(220.0, 100.0), insets(4.0), wraps = false)
      )

    discard manager.layoutSnapshot()
    check gpElastic in manager.glyphProperties(initGlyphIndex(0))

    storage.beginEditing()
    storage.replace(initTextRange(0, 1), "x")
    check storage.hasPendingEdit()
    check gpElastic notin manager.glyphProperties(initGlyphIndex(0))
    storage.replace(initTextRange(0, 1), "\t")
    check gpControl in manager.glyphProperties(initGlyphIndex(0))
    storage.replace(initTextRange(0, 1), "é")
    check gpControl notin manager.glyphProperties(initGlyphIndex(0))
    check gpElastic notin manager.glyphProperties(initGlyphIndex(0))
    storage.replace(initTextRange(0, 1), "\xFF")
    check gpControl notin manager.glyphProperties(initGlyphIndex(0))
    check gpElastic notin manager.glyphProperties(initGlyphIndex(0))
    check manager.glyphProperties(initGlyphIndex(10000)) == {gpNull}
    # The shaping backend rejects malformed UTF-8; restore valid text before reflow.
    storage.replace(initTextRange(0, 1), "é")
    storage.endEditing()
    check gpElastic notin manager.glyphProperties(initGlyphIndex(0))

  test "glyph properties without storage are null":
    let manager = newTextLayoutManager(
      nil, initTextContainer(initSize(220.0, 100.0), insets(4.0), wraps = false)
    )
    check manager.glyphProperties(initGlyphIndex(0)) == {gpNull}

  test "temporary attributes and invalidation APIs are observable":
    let
      storage = newTextStorage("Invalidate me")
      backend = newContractBackend()
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(180.0, 60.0), insets(0.0))
      )
      spy = newTextLayoutSignalSpy()
      tempAttributes = defaultTextAttributes(color(0.9, 0.1, 0.2), 16.0)

    manager.textLayoutBackend = backend
    spy.observeProtocol(manager, TextLayoutEvents)
    discard manager.layoutSnapshot()
    check manager.hasValidLayout()

    manager.setTemporaryAttributes(initTextRange(0, 4), tempAttributes)
    check manager.hasValidLayout()
    check spy.semanticInvalidations == 1
    check spy.lastInvalidations[^1].kind == tlikDisplay
    check manager.temporaryAttributeRuns(initTextRange(0, 4)).len == 1
    check manager.temporaryAttributesAt(1).foregroundColor ==
      tempAttributes.foregroundColor

    manager.invalidateCharacters(initTextRange(1, 3))
    check not manager.hasValidLayout()
    check spy.lastInvalidations[^1].kind == tlikCharacters
    discard manager.layoutSnapshot()
    check backend.requests[^1].invalidations[^1].kind == tlikCharacters
    check backend.requests[^1].invalidatedRanges[^1] == initTextRange(1, 3)

    manager.invalidateGlyphs(initGlyphRange(0, 2))
    check not manager.hasValidLayout()
    check spy.lastInvalidations[^1].kind == tlikGlyphs
    discard manager.layoutSnapshot()
    check backend.requests[^1].invalidations[^1].kind == tlikGlyphs
    check backend.requests[^1].invalidatedGlyphRanges[^1] == initGlyphRange(0, 2)

    manager.invalidateLayoutForCharacterRange(initTextRange(0, storage.len))
    check spy.lastInvalidations[^1].kind == tlikLayout

    manager.removeTemporaryAttributes(initTextRange(0, 4))
    check manager.temporaryAttributeRuns(initTextRange(0, 4)).len == 0

  test "layout delegate hooks generation metrics hyphenation and temporary runs":
    let
      delegate = newTextLayoutDelegateSpy()
      delegateAttributes = defaultTextAttributes(color(0.1, 0.2, 0.9), 14.0)
      manager = newTextLayoutManager(
        newTextStorage("Delegate text"),
        initTextContainer(initSize(220.0, 90.0), insets(3.0), wraps = false),
      )

    delegate.hyphenate = true
    delegate.lineSpacing = 2.0
    delegate.paragraphBefore = 1.0
    delegate.paragraphAfter = 3.0
    delegate.temporaryRuns =
      @[TextAttributeRun(range: initTextRange(0, 3), attributes: delegateAttributes)]
    manager.delegate = DynamicAgent(delegate)

    discard manager.layoutSnapshot()
    check delegate.completionCount == 1
    check manager.shouldHyphenate(initTextRange(0, 8), "Delegate")
    check manager.temporaryAttributeRuns(initTextRange(0, 3)).len == 1
    check manager.temporaryAttributesAt(1).foregroundColor ==
      delegateAttributes.foregroundColor

    let metrics = manager.lineFragmentMetrics(0)
    check metrics.isSome
    checkClose(metrics.get().lineSpacing, 2.0)
    checkClose(metrics.get().paragraphSpacingBefore, 1.0)
    checkClose(metrics.get().paragraphSpacingAfter, 3.0)
    checkClose(metrics.get().fragment.leading, 6.0)

    delegate.allowGlyphGeneration = false
    check manager.generatedGlyphsForTextRange(initTextRange(0, 4)).len == 0
    check delegate.shouldGenerateCalls >= 1

    delegate.allowGlyphGeneration = true
    check manager.generatedGlyphsForTextRange(initTextRange(0, 4)).len > 0

  test "background and non-contiguous layout flags are explicit first-pass switches":
    let manager = newTextLayoutManager(
      newTextStorage("Background"),
      initTextContainer(initSize(180.0, 60.0), insets(0.0)),
    )

    check not manager.usesBackgroundLayout()
    check not manager.allowsNonContiguousLayout()
    check not manager.hasNonContiguousLayout()

    manager.usesBackgroundLayout = true
    manager.allowsNonContiguousLayout = true
    manager.invalidateLayout(initTextRange(0, 4))
    manager.requestBackgroundLayout()

    check manager.usesBackgroundLayout()
    check manager.allowsNonContiguousLayout()
    check manager.hasValidLayout()
    manager.updateLayoutForTextRange(initTextRange(0, 4))
    manager.updateLayoutForGlyphRange(initGlyphRange(0, 2))
    manager.updateLayoutForContainer(initTextContainerIndex(0))

  test "figdraw snapshots hit-test blank and trailing hard-break lines":
    let
      storage = newTextStorage("A\n\nB\n")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(120.0, 120.0), insets(4.0), wraps = false)
      )
      snapshot = manager.layoutSnapshot()
      blank = manager.lineFragmentForTextIndex(2)
      trailing = manager.lineFragmentForTextIndex(storage.len)

    check snapshot.lineFragments.len >= 4
    check blank.isSome
    check blank.get().textRange.location == 2
    check blank.get().hardBreak
    check trailing.isSome
    check trailing.get().textRange == initTextRange(storage.len, 0)

    let
      blankRect = blank.get().fragmentRect
      trailingRect = trailing.get().fragmentRect
    check manager.textIndexAtPoint(
      initPoint(blankRect.origin.x + 1.0, blankRect.origin.y + 1.0)
    ) == 2
    check manager.textIndexAtPoint(
      initPoint(trailingRect.origin.x + 1.0, trailingRect.origin.y + 1.0)
    ) == storage.len

  test "figdraw wrapped selection caret affinity and range round trips stay coherent":
    let
      storage = newTextStorage("one two three four five six")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(38.0, 180.0), insets(0.0), wraps = true)
      )
      range = initTextRange(4, 16)
      fragments = manager.lineFragmentsForTextRange(range)
      lineRange = manager.lineRangeForTextRange(range)
      selection = manager.selectionRects(range)

    check fragments.len >= 2
    check lineRange.length == fragments.len.Natural
    check selection.len == fragments.len

    for fragment in fragments:
      if fragment.glyphRange.isEmpty:
        continue
      let
        roundTrip = manager.textRangeForGlyphRange(fragment.glyphRange)
        glyphRoundTrip = manager.glyphRangeForTextRange(roundTrip)
      check int(roundTrip.location) <= fragment.textRange.maxIndex
      check roundTrip.maxIndex >= int(fragment.textRange.location)
      check not glyphRoundTrip.isEmpty

    let
      wrappedBoundary = fragments[1].textRange.location
      positions = manager.caretPositions(int(wrappedBoundary))
    var foundBoundaryLine = false
    for position in positions:
      check position.textIndex.toInt == int(wrappedBoundary)
      check position.rect.size.height > 0.0
      if position.lineIndex == fragments[1].lineIndex:
        foundBoundaryLine = true
    check foundBoundaryLine

  test "cached arrangements retain every font used by the layout":
    let
      storage = newTextStorage("managed font ownership")
      manager = newTextLayoutManager(
        storage, initTextContainer(initSize(240.0, 60.0), insets(0.0))
      )

    discard manager.glyphArrangement()
    check manager.retainedFontCount > 0

    storage.replaceCharacters(initTextRange(0, storage.len), "replacement layout")
    discard manager.glyphArrangement()
    check manager.retainedFontCount > 0
