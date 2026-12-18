## One continuous conversation for MarkdownView's DocTree. Only expanded tools
## contribute their input/output to Markdown, layout and syntax highlighting.
import std/[os, sets, strutils, tables, uri]
import ../services/agentsessions/[types, patches]
import ./github

const
  AgentLinkPrefix* = "kosmo-agent:"
  AgentEditLinkPrefix* = AgentLinkPrefix & "edit/"
  AgentPromptLinkPrefix* = AgentLinkPrefix & "prompt/"
  AgentOpenLinkPrefix* = AgentLinkPrefix & "open/"
  AgentSessionLinkPrefix* = AgentLinkPrefix & "session"
  AgentCommandLinkPrefix* = AgentLinkPrefix & "command/"
  AgentGroupLinkPrefix* = AgentLinkPrefix & "group/"
  AgentApprovalLinkPrefix* = AgentLinkPrefix & "approve/"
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

func approvalLink*(decision: AgentApprovalDecision, id: string): string =
  ## A link that answers one pending request, such as `approve/deny/<id>`.
  let name = (
    case decision
    of adAllow: "allow"
    of adAllowSession: "session"
    of adDeny: "deny"
  )
  AgentApprovalLinkPrefix & name & "/" & encodeUrl(id, usePlus = false)

func parseApprovalLink*(
    link: string
): tuple[valid: bool, decision: AgentApprovalDecision, id: string] =
  if not link.startsWith(AgentApprovalLinkPrefix):
    return
  let
    rest = link[AgentApprovalLinkPrefix.len .. ^1]
    slash = rest.find('/')
  if slash <= 0:
    return
  case rest[0 ..< slash]
  of "allow":
    result.decision = adAllow
  of "session":
    result.decision = adAllowSession
  of "deny":
    result.decision = adDeny
  else:
    return
  result.id = decodeUrl(rest[slash + 1 .. ^1], decodePlus = false)
  result.valid = result.id.len > 0

proc approvalMarkdown*(provider: AgentProvider, approvals: seq[AgentApproval]): string =
  ## Requests the running turn waits on, each with its own answers.
  for approval in approvals:
    result.add "\n\n**" & ($provider).markdownText() & " needs approval · " &
      approval.title.markdownText() & "**\n\n"
    if approval.reason.len > 0:
      for line in approval.reason.splitLines():
        result.add "> " & line.markdownText() & "  \n"
      result.add "\n"
    if approval.detail.len > 0:
      let detail = approval.detail.truncated(CommandDetailBytes)
      result.add detail.fenced((if approval.shell: "bash" else: ""))
    result.add "[Allow](" & approvalLink(adAllow, approval.id) & ")"
    if approval.sessionScope:
      result.add " · [" & $adAllowSession & "](" &
        approvalLink(adAllowSession, approval.id) & ")"
    result.add " · [Deny](" & approvalLink(adDeny, approval.id) & ")\n"

func disclosure(expanded: bool): string =
  if expanded: "  ⌄" else: "  ›"

func chatSnippetLanguage*(source, link: string): string =
  ## Command links carry actual shell input. For ordinary backticks, only
  ## guess when the snippet has a recognizable command or code prefix.
  if link.startsWith(AgentCommandLinkPrefix) or link.startsWith(AgentGroupLinkPrefix):
    return "sh"
  let s = source.strip()
  if s.startsWith("#!/") and "sh" in s:
    return "sh"
  if s.startsWith("{\"") or s.startsWith("[{"):
    return "json"
  if s.startsWith("print(") or s.startsWith("def "):
    return "python"
  if s.startsWith("console.") or s.startsWith("function "):
    return "js"
  let space = s.find({' ', '\t'})
  if space <= 0:
    return
  case s[0 ..< space]
  of "proc", "func", "template", "iterator", "let", "var":
    "nim"
  of "echo", "printf", "git", "nim", "atlas", "atlas-run", "rg", "grep", "ls", "cat",
      "cd", "pwd", "find", "curl", "bash", "sh", "zsh", "python", "python3", "npm",
      "cargo", "make", "docker", "gh", "sudo", "export", "$":
    "sh"
  else:
    ""

proc commandPreview(command: ChatCommand): string =
  if command.shell:
    command.summary.markdownCode()
  else:
    command.summary.markdownText()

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
    label.add " · " & prompt.items[latest].command.commandPreview()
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
  var label = verb & command.commandPreview()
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
      elif input[0] in {'{', '['}:
        result.add fenced(input, "json")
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

proc promptLine(line: string): string =
  ## Preserve paired code spans without making prompt links or images active.
  var start, search: int
  while search < line.len:
    let first = line.find('`', search)
    if first < 0:
      break
    var stop = first + 1
    while stop < line.len and line[stop] == '`':
      inc stop
    search = stop
    var at = stop
    while at < line.len:
      let close = line.find('`', at)
      if close < 0:
        break
      at = close + 1
      while at < line.len and line[at] == '`':
        inc at
      if at - close == stop - first:
        search = at
        if chatSnippetLanguage(line[stop ..< close], "").len == 0:
          break
        result.add line[start ..< first].markdownText()
        result.add line[first ..< at]
        start = at
        break
  result.add line[start ..^ 1].markdownText()

proc messageMarkdown(text: string, prompt = false): string =
  ## Quote user text literally except for code. Close unfinished fences
  ## before the next tool or turn, including while a reply is streaming.
  let prefix = (if prompt: "> " else: "")
  var marker: char
  var width, hintAt: int
  for line in text.splitLines():
    result.add prefix
    let s = line.strip()
    var run: int
    if s.len >= 3 and s[0] in {'`', '~'}:
      while run < s.len and s[run] == s[0]:
        inc run
    if width == 0 and run >= 3 and (s[0] != '`' or s.find('`', run) < 0):
      marker = s[0]
      width = run
      if prompt:
        # Keep the language tag, but don't activate diagram or image rendering.
        let info = s[run ..^ 1].splitWhitespace()
        result.add s[0 ..< run]
        if info.len > 0 and
            info[0].allCharsInSet(Letters + Digits + {'_', '-', '+', '#', '.'}) and
            info[0].toLowerAscii() notin ["mermaid", "svg"]:
          result.add info[0]
      else:
        result.add line
      if run == s.len:
        hintAt = result.len
    elif width > 0:
      if run >= width and run == s.len and s[0] == marker:
        width = 0
        hintAt = 0
        result.add (if prompt: s else: line)
      else:
        if hintAt > 0 and s.len > 0:
          let language = chatSnippetLanguage(s, "")
          if language.len > 0:
            result.insert(language, hintAt)
          hintAt = 0
        result.add line
    elif prompt:
      result.add line.promptLine() & "  "
    else:
      result.add line
    result.add '\n'
  if width > 0:
    result.add prefix & repeat(marker, width) & "\n"
  result.add "\n"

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
  var links: Table[int, string]
  for span in session.changedTurns():
    let id = session.prompts[span.a].turnId
    let note =
      (if session.turnDiffs.getOrDefault(id).workspace: "  ·  Workspace" else: "")
    links[span.b] =
      "\n[View changes this turn  ›](" & AgentPromptLinkPrefix & $span.a & ")" & note &
      "\n\n"
  var navigation: seq[string]
  if session.gitBranch.len > 0:
    navigation.add session.gitBranch.markdownCode()
  if links.len > 0:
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
      if pos.prompt > 0:
        result.add links.getOrDefault(pos.prompt - 1)
      result.add "\n> **You**"
      if prompt.timestamp.len > 0:
        result.add " • " & prompt.timestamp.displayTime().markdownText()
      result.add "  \n"
      result.add messageMarkdown(prompt.text, prompt = true)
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
      result.add messageMarkdown(item.markdown)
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
  result.add links.getOrDefault(session.prompts.high)
