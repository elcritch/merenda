## Remember which stories the reader has opened, between launches.

import std/[os, sets, strutils]

import merenda/foundation/atomicfiles

const MaximumReadStories* = 5000
  ## Stories remembered; the oldest are forgotten first. Front-page stories
  ## are a day or two old, so this covers weeks of reading.

type ReadStories* = object ## Story ids in the order the reader opened them.
  ids: seq[string]
  known: HashSet[string]

func contains*(read: ReadStories, id: string): bool =
  id in read.known

func len*(read: ReadStories): int =
  read.ids.len

proc incl*(read: var ReadStories, id: string): bool {.discardable.} =
  ## Remember story `id`. False when it was already remembered.
  if id.len == 0 or id in read.known:
    return
  read.ids.add id
  read.known.incl id
  if read.ids.len > MaximumReadStories:
    let dropped = read.ids.len - MaximumReadStories
    for index in 0 ..< dropped:
      read.known.excl read.ids[index]
    read.ids = read.ids[dropped .. ^1]
  true

func `$`*(read: ReadStories): string =
  ## One id per line, oldest first.
  read.ids.join("\n")

proc parseReadStories*(text: string): ReadStories =
  for line in text.splitLines():
    let id = line.strip()
    if id.len > 0 and id.allCharsInSet(Digits):
      result.incl id

proc readStoriesPath*(): string =
  # Keep the original directory so existing read history carries over.
  getConfigDir() / "merenda-hn-browser" / "read-stories"

proc loadReadStories*(path = readStoriesPath()): ReadStories =
  ## The stories remembered at `path`, or none when it cannot be read.
  try:
    result = readFile(path).parseReadStories()
  except IOError:
    discard

proc save*(read: ReadStories, path = readStoriesPath()) =
  createDir(path.parentDir())
  atomicWriteFile(path, $read)
