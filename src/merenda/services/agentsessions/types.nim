## Shared values and transcript utilities for local coding agents.
import std/[json, os, strutils, times]
import threading/smartptrs
import ../filesystem/filekinds
export filekinds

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
    inputText, outputText: SharedPtr[string]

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
    text*: string
    timestamp*: string
    edits*: seq[AgentEdit]
    items*: seq[ChatItem] ## Visible events in transcript order.

  AgentSession* = object
    provider*: AgentProvider
    id*: string
    path*: string
    title*: string
    cwd*: string
    gitBranch*: string
    prompts*: seq[AgentPrompt]
    errorMessage*: string

  AgentSessionSummary* = object
    provider*: AgentProvider
    id*: string
    path*: string
    title*: string
    modified*: Time
    size*: int64

  AgentFileStamp* = object
    path*: string
    modified*: Time
    size*: int64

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
    transcriptPath*: string
    cwd*: string
    toolName*: string
    filePath*: string ## The target of an editing tool, when present.
    message*: string ## A notification message or a submitted prompt.
    notificationType*: string ## Such as `permission_prompt` or `auth_success`.

  AgentSessionStatus* = object
    activity*: AgentActivity
    detail*: string
    transcriptPath*: string
    cwd*: string

proc `input=`*(command: var ChatCommand, text: sink string) =
  command.inputText = newSharedPtr(string)
  command.inputText[] = move text

proc `output=`*(command: var ChatCommand, text: sink string) =
  command.outputText = newSharedPtr(string)
  command.outputText[] = move text

let emptyCommandText = ""

proc input*(command: ChatCommand): lent string =
  if command.inputText.isNil:
    return emptyCommandText
  return command.inputText[]

proc output*(command: ChatCommand): lent string =
  if command.outputText.isNil:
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

proc displayTime*(timestamp: string): string =
  ## Format an ISO 8601 transcript timestamp in local time.
  if timestamp.len < 19:
    return timestamp
  try:
    let time = parse(timestamp[0 .. 18], "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime()
    result = time.local().format("MMM d, HH:mm")
  except CatchableError:
    result = timestamp

func activityTitle*(activity: AgentActivity): string =
  case activity
  of caUnknown: ""
  of caIdle: "Idle"
  of caWorking: "Working"
  of caWaiting: "Needs input"
  of caEnded: "Ended"

proc addReply*(prompt: var AgentPrompt, text: string) =
  if text.strip().len > 0:
    prompt.items.add ChatItem(kind: ciReply, markdown: text)

proc addEdit*(prompt: var AgentPrompt, edit: sink AgentEdit) =
  prompt.items.add ChatItem(kind: ciEdit, editIndex: prompt.edits.len)
  prompt.edits.add edit
