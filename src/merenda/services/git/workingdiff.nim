## Compare the on-disk files at two points, even across a commit. Keep Git
## blob IDs for clean files and retain only dirty and untracked text in memory.
import std/[options, os, sets, strutils, tables, tempfiles]
import ./processes

const
  FileLimit = 2 * 1024 * 1024
  SnapshotLimit = 16 * 1024 * 1024
  PatchLimit = 8 * 1024 * 1024

type
  WorkingFile = object
    blob, text: string
    skipped: bool

  WorkingSnapshot* = object
    root: string
    files: Table[string, WorkingFile]

proc git(root: string, args: openArray[string], limit = SnapshotLimit): string =
  let command = runGitCommand(root, args, maxOutputBytes = limit)
  if command.exitCode != 0:
    raise newException(IOError, "Cannot read working tree")
  command.output

proc readSnapshot(root: string): WorkingSnapshot =
  for record in git(root, ["ls-files", "-s", "-z", "--", "."]).split('\0'):
    if record.len == 0:
      continue
    let tab = record.find('\t')
    if tab < 0:
      raise newException(IOError, "Unexpected Git index entry")
    let fields = record[0 ..< tab].split(' ')
    if fields.len != 3 or fields[1].len notin [40, 64]:
      raise newException(IOError, "Unexpected Git index entry")
    if fields[0] in ["100644", "100755"] and fields[2] == "0":
      result.files[record[tab + 1 .. ^1]] = WorkingFile(blob: fields[1])
  var remaining = SnapshotLimit
  for path in git(
    root, ["ls-files", "--modified", "--others", "--exclude-standard", "-z", "--", "."]
  )
      .split('\0'):
    if path.len == 0:
      continue
    if path.isAbsolute or ".." in path.split('/'):
      raise newException(IOError, "Unexpected Git path")
    let file = root / path
    if not file.fileExists():
      result.files.del(path)
      continue
    let info = getFileInfo(file, followSymlink = false)
    var entry: WorkingFile
    if info.kind != pcFile or info.size > min(remaining, FileLimit):
      entry.skipped = true
    else:
      entry.text = readFile(file)
      if '\0' in entry.text:
        entry.text = ""
        entry.skipped = true
      remaining -= entry.text.len
    result.files[path] = move entry
  result.root = root

proc workingSnapshot*(root: string): WorkingSnapshot =
  ## Best effort. Missing Git, an unreadable file or an oversized listing
  ## must never prevent an agent from starting.
  try:
    if root.len > 0:
      result = readSnapshot(root)
  except CatchableError:
    discard

proc content(snapshot: WorkingSnapshot, path: string): Option[string] =
  if path notin snapshot.files:
    return some("")
  let entry {.cursor.} = snapshot.files[path]
  if entry.blob.len == 0:
    return some(entry.text)
  let blob = runGitCommand(
    snapshot.root, ["cat-file", "blob", entry.blob], maxOutputBytes = FileLimit
  )
  if blob.exitCode == 0 and '\0' notin blob.output:
    return some(blob.output)

proc workingDiff*(before: WorkingSnapshot): string =
  ## Materialize only changed pairs, outside the project. Never update the
  ## real index, run git add, or write private files into Git's object store.
  if before.root.len == 0:
    return
  try:
    let after = readSnapshot(before.root)
    var paths: HashSet[string]
    for path, old in before.files:
      if not old.skipped and (
        path notin after.files or
        (not after.files[path].skipped and after.files[path] != old)
      ):
        paths.incl path
    for path, current in after.files:
      if not current.skipped and path notin before.files:
        paths.incl path
    if paths.len == 0 or paths.len > 128:
      return
    let stage = createTempDir("merenda-diff-", "")
    defer:
      removeDir(stage)
    createDir(stage / "a")
    createDir(stage / "b")
    var remaining = SnapshotLimit
    for path in paths:
      let old = before.content(path)
      let current = after.content(path)
      if old.isNone or current.isNone:
        continue
      remaining -= old.get.len + current.get.len
      if remaining < 0:
        return
      if path in before.files:
        createDir(parentDir(stage / "a" / path))
        writeFile(stage / "a" / path, old.get)
      if path in after.files:
        createDir(parentDir(stage / "b" / path))
        writeFile(stage / "b" / path, current.get)
    let diff = runGitCommand(
      stage,
      [
        "diff", "--no-index", "--no-prefix", "--no-renames", "--no-ext-diff",
        "--no-textconv", "--no-color", "--", "a", "b",
      ],
      maxOutputBytes = PatchLimit,
    )
    if diff.exitCode == 1 and diff.output.startsWith("diff --git "):
      result = diff.output
  except CatchableError:
    discard
