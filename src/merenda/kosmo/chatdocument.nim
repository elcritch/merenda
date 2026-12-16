## One continuous conversation for MarkdownView's DocTree. Only expanded tools
## contribute their input/output to Markdown, layout and syntax highlighting.
import std/[os, sets, strutils, tables]
import ../services/agentsessions/types
import ./github

const
  AgentLinkPrefix* = "kosmo-agent:"
  AgentEditLinkPrefix* = AgentLinkPrefix & "edit/"
  AgentPromptLinkPrefix* = AgentLinkPrefix & "prompt/"
  AgentOpenLinkPrefix* = AgentLinkPrefix & "open/"
  AgentSessionLinkPrefix* = AgentLinkPrefix & "session"
  AgentCommandLinkPrefix* = AgentLinkPrefix & "command/"
  AgentGroupLinkPrefix* = AgentLinkPrefix & "group/"
  CommandDetailBytes = 24 * 1024
  MaxExpandedCommands* = 3

type
  ChatPosition* = object
    prompt*, item*: int ## -1 denotes the user's message.
    groupSize*: int ## Only the first command of a foldable run has a size.

  OpenCommands* = OrderedTable[string, string] ## Position to recorded tool ID.

func commandKey*(pos: ChatPosition): string =
  $pos.prompt & "-" & $pos.item

func chatPositions*(session: AgentSession): seq[ChatPosition] =
  for i, prompt in session.prompts:
    result.add ChatPosition(prompt: i, item: -1)
    var consecutive: int
    for j, item in prompt.items:
      result.add ChatPosition(prompt: i, item: j)
      if item.kind == ciCommand:
        inc consecutive
        if consecutive >= 3:
          result[^consecutive].groupSize = consecutive
      else:
        consecutive = 0

func editLabel(edit: AgentEdit): string =
  case edit.status
  of cesPending:
    "Pending"
  of cesFailed:
    "Not applied"
  of cesApplied:
    if edit.patch.len == 0:
      "Diff unavailable"
    elif edit.created:
      "Created"
    elif edit.deleted:
      "Deleted"
    else:
      (if edit.previousPath.len > 0: "Moved" else: "Edited")

proc editRow(edit: AgentEdit, root: string): string =
  var path = edit.filePath
  if root.len > 0 and path.isAbsolute():
    try:
      let relative = relativePath(path, root)
      if not relative.startsWith(".."):
        path = relative
    except ValueError:
      discard
  let label = path.markdownText()
  if edit.status == cesApplied and edit.patch.len > 0:
    result =
      "[" & edit.editLabel() & " " & label & "  ›](" & AgentEditLinkPrefix &
      edit.editId & ")"
    if edit.additions > 0:
      result.add "   +" & $edit.additions
    if edit.deletions > 0:
      result.add "   −" & $edit.deletions
    if not edit.deleted:
      result.add "   [Open ↗](" & AgentOpenLinkPrefix & edit.editId & ")"
  else:
    result = label & " · " & edit.editLabel()
  result.add "  \n"

func fenced(text: string, language = ""): string =
  # A tool may print arbitrary Markdown, including closing fences and links.
  var width = 3
  var run: int
  for ch in text:
    if ch == '`':
      inc run
      width = max(width, run + 1)
    else:
      run = 0
  let fence = "`".repeat(width)
  fence & language & "\n" & text & "\n" & fence & "\n\n"

func disclosure(expanded: bool): string =
  if expanded: "  ⌄" else: "  ›"

proc groupRow(prompt: AgentPrompt, pos: ChatPosition, expanded, active: bool): string =
  var shell = true
  var running, failed: int
  var latest = pos.item + pos.groupSize - 1
  for i in pos.item ..< pos.item + pos.groupSize:
    let command {.cursor.} = prompt.items[i].command
    shell = shell and command.shell
    case command.status
    of "Running":
      inc running
      latest = i
    of "Done":
      discard
    else:
      inc failed
  let count = $pos.groupSize
  var label =
    if running > 0:
      count & (if shell: " commands" else: " tools") & " · " & $running & " running"
    elif shell:
      "Ran " & count & " commands"
    else:
      "Used " & count & " tools"
  if failed > 0:
    label.add " · " & $failed & " failed"
  if not expanded and (running > 0 or active):
    label.add " · " & prompt.items[latest].command.summary.markdownText()
  "[" & label & disclosure(expanded) & "](" & AgentGroupLinkPrefix & pos.commandKey() &
    ")  \n"

proc commandRow(command: ChatCommand, key: string, expanded: OpenCommands): string =
  let verb =
    if command.status == "Running":
      (if command.shell: "Running " else: "Using ")
    elif command.shell:
      "Ran "
    else:
      "Used "
  var label = verb & command.summary.markdownText()
  if command.status notin ["Done", "Running"]:
    label.add "  ·  " & command.status
  result =
    "[" & label & disclosure(key in expanded) & "](" & AgentCommandLinkPrefix & key &
    ")  \n"
  if key in expanded:
    result.add "\n"
    var body: string
    if command.input.len > 0:
      let input = command.input.truncated(CommandDetailBytes)
      if command.shell:
        # Keep the source copyable and let Matter classify just the command.
        result.add fenced(input, "sh")
      else:
        body = input & "\n\n"
    if command.output.len == 0:
      body.add (
        if command.status == "Running": "Waiting for a result…"
        else: "No output recorded."
      )
    else:
      body.add command.output.truncated(CommandDetailBytes).strip(leading = false)
      if command.output.len > CommandDetailBytes:
        body.add "\n[Output truncated]"
    result.add fenced(body)

proc assistantMarkdown(text: string): string =
  ## Close an unfinished code fence in a live message so it cannot consume
  ## the next command or turn.
  var marker: char
  var width: int
  for line in text.splitLines():
    let s = line.strip()
    if s.len < 3 or s[0] notin {'`', '~'}:
      continue
    var run = 1
    while run < s.len and s[run] == s[0]:
      inc run
    if width == 0 and run >= 3:
      marker = s[0]
      width = run
    elif s[0] == marker and run >= width and run == s.len:
      width = 0
  result = text
  if width > 0:
    result.add "\n" & repeat(marker, width)
  result.add "\n\n"

proc chatMarkdown*(
    session: AgentSession,
    root: string,
    positions: seq[ChatPosition],
    expanded: OpenCommands,
    groups: HashSet[string],
    active = false,
): string =
  if session.errorMessage.len > 0:
    return "Could not read this chat. " & session.errorMessage.markdownText()
  if positions.len == 0:
    return "Waiting for the first message…"
  var changes: int
  for prompt in session.prompts:
    for edit in prompt.edits:
      if edit.patch.len > 0:
        inc changes
  var navigation: seq[string]
  if session.gitBranch.len > 0:
    navigation.add session.gitBranch.markdownCode()
  if changes > 0:
    navigation.add "[View all edits  ›](" & AgentSessionLinkPrefix & ")"
  if navigation.len > 0:
    result.add navigation.join("  ·  ") & "\n\n"
  var speaking = false
  var compact = false
  var skipUntil, indentUntil: int
  for index, pos in positions:
    if index < skipUntil:
      continue
    let prompt {.cursor.} = session.prompts[pos.prompt]
    if pos.item < 0:
      result.add "\n> **You**"
      if prompt.timestamp.len > 0:
        result.add "   ·   " & prompt.timestamp.displayTime().markdownText()
      result.add "  \n"
      for line in prompt.text.splitLines():
        result.add "> " & line.markdownText() & "  \n"
      result.add "\n"
      speaking = false
      compact = false
      continue
    let item {.cursor.} = prompt.items[pos.item]
    if not speaking:
      result.add "**" & $session.provider & "**\n\n"
      speaking = true
    case item.kind
    of ciReply:
      if compact:
        result.add "\n"
      result.add assistantMarkdown(item.markdown)
      compact = false
    of ciCommand:
      if pos.groupSize > 0:
        let opened = pos.commandKey() in groups
        result.add groupRow(
          prompt, pos, opened, active and index + pos.groupSize == positions.len
        )
        if opened:
          indentUntil = index + pos.groupSize
        else:
          skipUntil = index + pos.groupSize
      if index >= skipUntil:
        if index < indentUntil:
          result.add " "
        result.add commandRow(item.command, pos.commandKey(), expanded)
      compact = true
    of ciEdit:
      result.add editRow(prompt.edits[item.editIndex], root)
      compact = true
    if (
      pos.item == prompt.items.high or
      (index < skipUntil and pos.item + pos.groupSize == prompt.items.len)
    ) and prompt.edits.len > 1 and prompt.id.len > 0:
      result.add "\n[View edits for this turn  ›](" & AgentPromptLinkPrefix & prompt.id &
        ")\n\n"
