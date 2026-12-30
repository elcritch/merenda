## Detached geometry for document decorations and embedded content.
## The text layout worker builds this alongside the corresponding snapshot.

import std/[algorithm, hashes]
from figdraw import GlyphArrangement, glyphCount, glyphRect, glyphSourceRange
import ../core/types
import ./[textlayouttypes, texttypes]

type
  DocumentRangeKind* = enum
    drkCode
    drkTable
    drkGrid
    drkHeading
    drkQuote
    drkMedia

  DocumentRange* = object
    range*: TextRange
    fillsLine*: bool
    embeddedSize*: Size

  DocumentRangeQueries* = array[DocumentRangeKind, seq[DocumentRange]]

  DocumentRangeGeometry* = object
    rect*, firstLineRect*, lineBounds*, mediaAnchor*: Rect

  DocumentRangeEntry = object
    index: int
    minY, maxY, subtreeMaxY: float32

  DocumentRangeIndex* = object
    layoutHash*: Hash
    geometry*: array[DocumentRangeKind, seq[DocumentRangeGeometry]]
    entries: array[DocumentRangeKind, seq[DocumentRangeEntry]]

  IndexedLine = object
    index: int
    start, maxStop: int

func rangesOverlap*(left, right: TextRange): bool =
  let
    leftStart = int(left.location)
    rightStart = int(right.location)
  if left.length == 0:
    return leftStart >= rightStart and leftStart <= right.maxIndex
  if right.length == 0:
    return rightStart >= leftStart and rightStart <= left.maxIndex
  leftStart < right.maxIndex and rightStart < left.maxIndex

proc indexLines(fragments: openArray[TextLineFragment]): seq[IndexedLine] =
  result = newSeqOfCap[IndexedLine](fragments.len)
  var ordered = true
  for index, fragment in fragments:
    let start = int(fragment.textRange.location)
    if index > 0 and start < result[^1].start:
      ordered = false
    result.add IndexedLine(index: index, start: start)
  if not ordered:
    result.sort(
      proc(a, b: IndexedLine): int =
        cmp(a.start, b.start)
    )
  var maxStop = 0
  for line in result.mitems:
    maxStop = max(maxStop, fragments[line.index].textRange.maxIndex)
    line.maxStop = maxStop

func mediaSelectionAnchor(
    arrangement: GlyphArrangement,
    fragment: TextLineFragment,
    range: TextRange,
    origin: Point,
): Rect =
  # Markdown reserves each attachment with a single rune on its own line.
  # Match the selection band: the source rune controls width, all glyphs
  # on the line (including the break glyph) determine vertical bounds.
  if range.length != 1 or fragment.glyphRange.length == 0:
    return
  var
    left, top = high(float32)
    right, bottom = low(float32)
  let start = int(Natural(fragment.glyphRange.location))
  for glyph in start ..< start + int(fragment.glyphRange.length):
    let
      bounds = arrangement.glyphRect(glyph)
      source = arrangement.glyphSourceRange(glyph)
    top = min(top, bounds.y)
    bottom = max(bottom, bounds.y + bounds.h)
    if source.runeStart < range.maxIndex and int(range.location) < source.runeEnd:
      if source.runeStart != int(range.location) or source.runeEnd != range.maxIndex:
        return
      left = min(left, min(bounds.x, bounds.x + bounds.w))
      right = max(right, max(bounds.x, bounds.x + bounds.w))
  if left < right and top < bottom:
    rect(origin.x + left, origin.y + top, right - left, bottom - top)
  else:
    Rect()

proc rangeGeometry(
    query: DocumentRange,
    fragments: openArray[TextLineFragment],
    lines: openArray[IndexedLine],
    arrangement: GlyphArrangement,
    resolvesMedia: bool,
    origin: Point,
): DocumentRangeGeometry =
  let start = int(query.range.location)
  var
    index = lines.lowerBound(
      start,
      proc(line: IndexedLine, position: int): int =
        cmp(line.maxStop, position),
    )
    firstLine = fragments.len
    blanks: Rect
  while index < lines.len and lines[index].start <= query.range.maxIndex:
    let
      fragmentIndex = lines[index].index
      fragment = fragments[fragmentIndex]
    inc index
    if not fragment.textRange.rangesOverlap(query.range):
      continue
    result.lineBounds = result.lineBounds.union(fragment.fragmentRect)
    if resolvesMedia:
      result.mediaAnchor = result.mediaAnchor.union(
        arrangement.mediaSelectionAnchor(fragment, query.range, origin)
      )
    if fragment.usedRect.isEmpty:
      blanks = blanks.union(fragment.fragmentRect)
      continue
    var lineRect = fragment.usedRect
    if query.fillsLine:
      lineRect.w = max(fragment.fragmentRect.maxX - lineRect.minX, 0)
    if fragmentIndex < firstLine:
      result.firstLineRect = lineRect
      firstLine = fragmentIndex
    result.rect = result.rect.union(lineRect)
  # Blank lines extend the decoration vertically without widening its indent.
  if result.rect.isEmpty:
    result.rect = blanks
    result.firstLineRect = blanks
  elif not blanks.isEmpty:
    let top = min(result.rect.minY, blanks.minY)
    result.rect.h = max(result.rect.maxY, blanks.maxY) - top
    result.rect.y = top

proc recordSubtreeMaxY(
    entries: var openArray[DocumentRangeEntry], first, stop: int
): float32 =
  # The midpoint represents the sorted interval and the subtree on either
  # side. Recording the subtree's maximum end lets a long enclosing quote
  # coexist with many short ranges without forcing a scan from the quote.
  if first >= stop:
    return low(float32)
  let middle = first + (stop - first) div 2
  result = max(entries[middle].maxY, entries.recordSubtreeMaxY(first, middle))
  result = max(result, entries.recordSubtreeMaxY(middle + 1, stop))
  entries[middle].subtreeMaxY = result

proc buildDocumentRangeIndex*(
    snapshot: TextLayoutSnapshot,
    queries: DocumentRangeQueries,
    arrangement: GlyphArrangement,
): DocumentRangeIndex =
  result.layoutHash = snapshot.layoutHash
  let lines = indexLines(snapshot.lineFragments)
  for kind in DocumentRangeKind:
    result.geometry[kind] = newSeqOfCap[DocumentRangeGeometry](queries[kind].len)
    for index, query in queries[kind]:
      let geometry = query.rangeGeometry(
        snapshot.lineFragments,
        lines,
        arrangement,
        kind == drkMedia and snapshot.containers.len == 1 and
          arrangement.glyphCount() > 0,
        snapshot.containerRect.origin,
      )
      result.geometry[kind].add geometry
      let bounds =
        case kind
        of drkMedia, drkQuote:
          geometry.lineBounds
        of drkGrid:
          if geometry.firstLineRect.isEmpty:
            geometry.lineBounds
          else:
            geometry.lineBounds.union(
              rect(geometry.firstLineRect.origin, query.embeddedSize)
            )
        else:
          geometry.rect
      if not bounds.isEmpty:
        result.entries[kind].add DocumentRangeEntry(
          index: index, minY: bounds.minY, maxY: bounds.maxY
        )
    result.entries[kind].sort do(a, b: DocumentRangeEntry) -> int:
      cmp(a.minY, b.minY)
    discard result.entries[kind].recordSubtreeMaxY(0, result.entries[kind].len)

proc collectVisibleRanges(
    entries: openArray[DocumentRangeEntry],
    first, stop: int,
    visible: Rect,
    indices: var seq[int],
) =
  if first >= stop or entries[first].minY > visible.maxY:
    return
  let
    middle = first + (stop - first) div 2
    entry = entries[middle]
  if entry.subtreeMaxY < visible.minY:
    return
  entries.collectVisibleRanges(first, middle, visible, indices)
  if entry.minY <= visible.maxY and entry.maxY >= visible.minY:
    indices.add entry.index
  entries.collectVisibleRanges(middle + 1, stop, visible, indices)

proc documentRangesInViewport*(
    layout: DocumentRangeIndex, kind: DocumentRangeKind, visible: Rect
): seq[int] =
  ## Test vertical coverage only. The caller applies decoration-specific inset,
  ## clipping, and horizontal hit testing.
  if not visible.isEmpty:
    let entries {.cursor.} = layout.entries[kind]
    entries.collectVisibleRanges(0, entries.len, visible, result)

func documentRangeIndexBytes*(layout: DocumentRangeIndex): int =
  for kind in DocumentRangeKind:
    result += layout.geometry[kind].len * sizeof(DocumentRangeGeometry)
    result += layout.entries[kind].len * sizeof(DocumentRangeEntry)
