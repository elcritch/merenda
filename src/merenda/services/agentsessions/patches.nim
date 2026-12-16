## Build Git-compatible patches for the Kosmo diff reader.
import std/[os, strutils, tables]
import ./types

proc relativeDiffPath*(filePath, root: string): string =
  ## A diff path relative to `root`, using `..` for files outside it, so the
  ## Git Diff view resolves each file against the session's working directory.
  result = filePath
  if root.len > 0 and filePath.isAbsolute():
    try:
      result = relativePath(filePath, root)
    except ValueError:
      discard
  result = result.replace('\\', '/')

proc addPatchLine*(edit: var AgentEdit, line: string) =
  edit.patch.add line
  edit.patch.add '\n'
  if line.startsWith('+'):
    inc edit.additions
  elif line.startsWith('-'):
    inc edit.deletions

proc addHeader*(edit: var AgentEdit, path: string, created: bool) =
  edit.patch = "diff --git a/" & path & " b/" & path & "\n"
  if created:
    edit.patch.add "new file mode 100644\n--- /dev/null\n"
  else:
    edit.patch.add "--- a/" & path & "\n"
  edit.patch.add "+++ b/" & path & "\n"

func contentLines*(text: string): seq[string] =
  if text.len > 0:
    result = text.splitLines()
    if text.endsWith('\n'):
      result.setLen(result.len - 1)

proc addReplacementHunk*(edit: var AgentEdit, oldText, newText: string) =
  ## Fallback when the agent did not record line numbers for an edit.
  let
    oldLines = oldText.contentLines()
    newLines = newText.contentLines()
  edit.patch.add "@@ -1," & $oldLines.len & " +1," & $newLines.len & " @@\n"
  for line in oldLines:
    edit.addPatchLine("-" & line)
  for line in newLines:
    edit.addPatchLine("+" & line)

proc combinedPatch*(edits: openArray[AgentEdit]): string =
  ## Join applied edits into one diff, with one section per file in first-edit
  ## order. Later hunks keep the line numbers recorded when they were made.
  var
    order: seq[string]
    sections: Table[string, string]
  for edit in edits:
    if edit.status != cesApplied or edit.patch.len == 0:
      continue
    if edit.filePath notin sections:
      order.add edit.filePath
      sections[edit.filePath] = edit.patch
    else:
      let hunk = edit.patch.find("\n@@ ")
      if hunk >= 0:
        sections[edit.filePath].add edit.patch[hunk + 1 .. ^1]
  for path in order:
    result.add sections[path]

iterator changedTurns*(session: AgentSession): Slice[int] =
  ## A steer adds another prompt in the same turn. Link the whole group once,
  ## including turns which ended with no reply or a folded command group.
  var first = 0
  var changed = false
  for i, prompt in session.prompts:
    for edit in prompt.edits:
      if edit.status == cesApplied and edit.patch.len > 0:
        changed = true
        break
    let id = prompt.turnId
    if id.len > 0 and i < session.prompts.high and session.prompts[i + 1].turnId == id:
      continue
    if changed or session.turnDiffs.getOrDefault(id).patch.len > 0:
      yield first .. i
    first = i + 1
    changed = false

proc changesForTurn*(session: AgentSession, prompts: Slice[int]): TurnDiff =
  let id = session.prompts[prompts.a].turnId
  result = session.turnDiffs.getOrDefault(id)
  if result.patch.len > 0:
    return
  var edits: seq[AgentEdit]
  for index in prompts:
    edits.add session.prompts[index].edits
  result = turnDiff(session.cwd, edits.combinedPatch())
