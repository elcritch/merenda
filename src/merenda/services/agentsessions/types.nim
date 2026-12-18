## Shared values and transcript utilities for local coding agents.
import std/[json, options, os, strutils, tables, times]
import thetos/[box, trievec]

const
  AgentSessionListLimit* = 30
  AgentPromptPreviewLimit* = 4_000
  AgentHookTextLimit* = 2_000

type
  AgentProvider* = enum
    apClaude = "Claude Code"
    apCodex = "Codex"

  AgentFilter* = enum
    afAll = "All"
    afClaude = "Claude Code"
    afCodex = "Codex"

  AgentKey* = tuple[provider: AgentProvider, id: string]

  TurnSettings* = object ## Empty values inherit the client's settings.
    model*, effort*: string
    access*: string ## Claude Code's permission mode or Codex's sandbox mode.
    serviceTier*: string ## Codex service tier. `default` requests standard routing.

  AgentEditStatus* = enum
    cesPending ## The tool call has no result yet.
    cesApplied
    cesFailed ## The tool reported an error or the user rejected it.

  AgentEdit* = object
    editId*: string
    tool*: string
    filePath*: string ## Absolute path written by the tool.
    timestamp*: string
    status*: AgentEditStatus
    created*, deleted*: bool
    previousPath*: string
    patch*: string ## A unified Git diff for `filePath`; empty while pending.
    additions*, deletions*: int

  ChatItemKind* = enum
    ciReply
    ciCommand
    ciEdit

  ChatCommand* = object
    ## The reader and the UI share immutable payloads across snapshots.
    id*, summary*, status*: string
    shell*: bool
    inputText, outputText: Box[string]

  ChatItem* = object
    case kind*: ChatItemKind
    of ciReply:
      markdown*: string
    of ciCommand:
      command*: ChatCommand
    of ciEdit:
      editIndex*: int

  AgentPrompt* = object
    id*: string
    turnId*: string ## Steering messages can share the original turn.
    text*: string
    timestamp*: string
    edits*: seq[AgentEdit]
    items*: seq[ChatItem] ## Visible events in transcript order.
    outputTokens*: int ## Tokens the agent generated in reply, when recorded.

  AgentHistory* = object
    ## A snapshot shares its tree and prompt payloads until a prompt changes.
    entries: TrieVec[Box[AgentPrompt]]

  TurnDiff* = object
    root*: string
    workspace*: bool
    content: Box[string]

  AgentSession* = object
    provider*: AgentProvider
    id*: string
    path*: string
    title*: string
    cwd*: string
    gitBranch*: string
    settings*: TurnSettings ## The model and effort of the latest recorded turn.
    turnAborted*: bool
    activeTurn*: Option[string] ## An open transcript turn, possibly without an ID.
    modified*: Time ## When a Claude transcript last changed; zero if unknown.
    turnDiffs*: Table[string, TurnDiff]
    prompts*: AgentHistory
    errorMessage*: string

  AgentSessionSummary* = object
    provider*: AgentProvider
    working*: bool ## Open transcript turn, before live or hook status overrides.
    id*: string
    path*: string
    title*: string
    modified*: Time
    size*: int64

  AgentFileStamp* = object
    path*: string
    modified*: Time
    size*: int64

  AgentApprovalDecision* = enum
    adAllow = "Allow"
    adAllowSession = "Allow for this session"
    adDeny = "Deny"

  AgentApproval* = object
    ## A tool call that waits until the person allows or denies it.
    id*: string
    title*: string ## Such as `Write · notes.txt`.
    detail*: string ## The command or the tool's input.
    reason*: string
    shell*: bool ## Show `detail` as a shell script.
    sessionScope*: bool ## The client can stop asking for similar requests.

  AgentActivity* = enum
    caUnknown
    caIdle
    caWorking
    caWaiting
    caEnded

  AgentHookEvent* = object ## The fields Kosmo uses from one agent hook invocation.
    provider*: AgentProvider
    name*: string ## `hook_event_name`, such as `PostToolUse`.
    sessionId*: string
    turnId*: string
    transcriptPath*: string
    cwd*: string
    toolName*: string
    filePath*: string ## The target of an editing tool, when present.
    message*: string ## A notification message or a submitted prompt.
    notificationType*: string ## Such as `permission_prompt` or `auth_success`.

  AgentSessionStatus* = object
    activity*: AgentActivity
    turnId*: string
    detail*: string
    transcriptPath*: string
    cwd*: string

func len*(history: AgentHistory): int =
  history.entries.len

func high*(history: AgentHistory): int =
  history.entries.high

func `[]`*(history: AgentHistory, index: Natural | BackwardsIndex): lent AgentPrompt =
  history.entries[index][]

iterator items*(history: AgentHistory): lent AgentPrompt =
  for entry in history.entries:
    yield entry[]

iterator pairs*(history: AgentHistory): tuple[key: int, val: lent AgentPrompt] =
  var index = 0
  for prompt in history:
    yield (index, prompt)
    inc index

proc add*(history: var AgentHistory, prompt: sink AgentPrompt) =
  history.entries.add box(prompt)

proc pop*(history: var AgentHistory): AgentPrompt =
  history.entries.pop().unbox()

template editPrompt(history: var AgentHistory, index: Natural, body: untyped) =
  # Release this vector's reference before mget so parsing successive events
  # updates a uniquely owned prompt in place. Only older snapshots force a copy.
  block:
    var entry = history.entries[index]
    history.entries[index] = default(Box[AgentPrompt])
    defer:
      history.entries[index] = entry
    template prompt(): untyped {.inject.} =
      entry.mget()

    body

proc commandText(text: sink string): Box[string] =
  if text.len > 0:
    result = box(text)

proc turnDiff*(root: string, patch: sink string, workspace = false): TurnDiff =
  if patch.startsWith("diff --git ") or patch.startsWith("--- "):
    result = TurnDiff(root: root, workspace: workspace, content: box(patch))

proc `input=`*(command: var ChatCommand, text: sink string) =
  command.inputText = commandText(text)

proc `output=`*(command: var ChatCommand, text: sink string) =
  command.outputText = commandText(text)

let emptyCommandText = ""

proc patch*(diff: TurnDiff): lent string =
  if diff.content.isEmpty:
    return emptyCommandText
  return diff.content[]

proc markTurn*(history: var AgentHistory, index: Natural, id: string) =
  if id.len > 0 and history[index].turnId != id:
    history.editPrompt(index):
      prompt.turnId = id

proc input*(command: ChatCommand): lent string =
  if command.inputText.isEmpty:
    return emptyCommandText
  return command.inputText[]

proc output*(command: ChatCommand): lent string =
  if command.outputText.isEmpty:
    return emptyCommandText
  return command.outputText[]

func key*(session: AgentSession | AgentSessionSummary): AgentKey =
  (session.provider, session.id)

func includes*(filter: AgentFilter, provider: AgentProvider): bool =
  filter == afAll or (filter == afClaude and provider == apClaude) or
    (filter == afCodex and provider == apCodex)

func firstLine*(text: string): string =
  for line in text.splitLines():
    let stripped = line.strip()
    if stripped.len > 0:
      return stripped

func truncated*(text: string, limit: int): string =
  if text.len <= limit:
    return text
  var cut = limit
  while cut > 0 and (text[cut].ord and 0xC0) == 0x80:
    dec cut
  text[0 ..< cut] & "…"

iterator arrayItems*(node: JsonNode): JsonNode =
  ## Yield array elements, ignoring missing or mistyped values.
  if not node.isNil and node.kind == JArray:
    for item in node:
      yield item

proc fileStamp*(path: string): AgentFileStamp =
  result.path = path
  try:
    let info = getFileInfo(path)
    result.modified = info.lastWriteTime
    result.size = info.size
  except OSError:
    discard

proc displayTime*(timestamp: Time): string =
  ## Format a chat timestamp in the local time zone.
  timestamp.local().format("MMM d '·' HH:mm")

proc displayTime*(timestamp: string): string =
  ## Format an ISO 8601 transcript timestamp in local time.
  if timestamp.len < 19:
    return timestamp
  try:
    let time = parse(timestamp[0 .. 18], "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime()
    result = time.displayTime()
  except CatchableError:
    result = timestamp

func activityTitle*(activity: AgentActivity): string =
  case activity
  of caUnknown: ""
  of caIdle: "Idle"
  of caWorking: "Working"
  of caWaiting: "Needs input"
  of caEnded: "Ended"

proc addReply*(prompt: var AgentPrompt, text: sink string) =
  if not text.isEmptyOrWhitespace():
    prompt.items.add ChatItem(kind: ciReply, markdown: text)

proc addEdit*(prompt: var AgentPrompt, edit: sink AgentEdit) =
  prompt.items.add ChatItem(kind: ciEdit, editIndex: prompt.edits.len)
  prompt.edits.add edit

proc addReply*(history: var AgentHistory, index: Natural, text: sink string) =
  history.editPrompt(index):
    prompt.addReply(text)

proc addOutputTokens*(history: var AgentHistory, index: Natural, tokens: int) =
  history.editPrompt(index):
    prompt.outputTokens += tokens

proc addEdit*(history: var AgentHistory, index: Natural, edit: sink AgentEdit) =
  history.editPrompt(index):
    prompt.addEdit(edit)

proc replaceEdit*(
    history: var AgentHistory, index, position: Natural, edit: sink AgentEdit
) =
  history.editPrompt(index):
    prompt.edits[position] = edit

proc addCommand*(history: var AgentHistory, index: Natural, command: sink ChatCommand) =
  history.editPrompt(index):
    prompt.items.add ChatItem(kind: ciCommand, command: command)

proc finishCommand*(
    history: var AgentHistory, index, position: Natural, completion: sink ChatCommand
) =
  ## A completion can omit the command line. Keep the original row and input.
  history.editPrompt(index):
    prompt.items[position].command.outputText = completion.outputText
    prompt.items[position].command.status = completion.status

proc updateLiveReply*(history: var AgentHistory, offset: Natural, delta: string) =
  ## A command separates adjacent reply blocks. Offsets are local to the block.
  history.editPrompt(history.high):
    if prompt.items.len == 0 or prompt.items[^1].kind != ciReply:
      prompt.items.add ChatItem(kind: ciReply)
    prompt.items[^1].markdown.setLen(offset)
    prompt.items[^1].markdown.add delta

proc interruptCommands*(history: var AgentHistory, stopped: bool, promptCount = 1) =
  ## The child exited without reporting a final result for these rows.
  for i in max(0, history.len - promptCount) ..< history.len:
    history.editPrompt(i):
      for item in prompt.items.mitems:
        if item.kind == ciCommand and item.command.status == "Running":
          item.command.status = (if stopped: "Stopped" else: "Interrupted")
