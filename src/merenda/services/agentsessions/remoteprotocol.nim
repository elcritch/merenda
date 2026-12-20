## Value representations exchanged with kosmo-agent-helper. Keep the
## immutable transcript containers and process handles local to each end.
import std/[json, jsonutils, times]
import ./[types, profiles, models, ratelimits, livechat]
import ../remote/projects

type
  RemoteChat* = object
    id*: int
    session*: AgentSession
    directory*, prompt*, activity*, externalTurn*, backgroundWork*: string
    started*: Time
    settings*: TurnSettings
    approvals*: seq[AgentApproval]
    running*, background*: bool
    promptCount*, outputTokens*: int

  RemoteWelcome* = object
    project*: string
    persistent*: bool
    reason*: string
    directories*: array[AgentProvider, string]
    profiles*: seq[AgentProfile]
    chats*: seq[RemoteChat]
    lastRunner*: int

  AgentEventKind* = enum
    remoteHello
    remoteListing
    remoteCheck
    remoteLimits
    remoteCatalog
    remoteUpdate

  RemoteAgentEvent* = object
    generation*: uint64
    case kind*: AgentEventKind
    of remoteHello:
      welcome*: RemoteWelcome
    of remoteListing:
      project*: string
      sessions*: seq[AgentSessionSummary]
      session*: AgentSession
    of remoteCheck:
      changed*: bool
    of remoteLimits:
      directory*: string
      limits*: AgentRateLimits
    of remoteCatalog:
      provider*: AgentProvider
      catalog*: AgentCatalog
    of remoteUpdate:
      update*: ChatUpdate

proc toJsonHook*(value: Time): JsonNode =
  %*[value.toUnix(), value.nanosecond]

proc fromJsonHook*(value: var Time, node: JsonNode) =
  value = initTime(node[0].getBiggestInt(), node[1].getInt())

proc toJsonHook*(value: ChatCommand): JsonNode =
  %*{
    "id": value.id,
    "summary": value.summary,
    "status": value.status,
    "shell": value.shell,
    "input": value.input,
    "output": value.output,
  }

proc fromJsonHook*(value: var ChatCommand, node: JsonNode) =
  value = ChatCommand(
    id: node["id"].getStr(),
    summary: node["summary"].getStr(),
    status: node["status"].getStr(),
    shell: node["shell"].getBool(),
  )
  value.input = node["input"].getStr()
  value.output = node["output"].getStr()

proc toJsonHook*(value: TurnDiff): JsonNode =
  %*{"root": value.root, "patch": value.patch, "workspace": value.workspace}

proc fromJsonHook*(value: var TurnDiff, node: JsonNode) =
  value =
    turnDiff(node["root"].getStr(), node["patch"].getStr(), node["workspace"].getBool())

proc toJsonHook*(value: AgentHistory): JsonNode =
  result = newJArray()
  for prompt in value:
    result.add toJson(prompt)

proc fromJsonHook*(value: var AgentHistory, node: JsonNode) =
  for item in node.items:
    value.add item.jsonTo(AgentPrompt)

proc decodeEvent(connection: ProjectConnection, event: JsonNode): RemoteAgentEvent =
  let operation = event["method"].getStr()
  if operation == "error":
    raise newException(IOError, event["message"].getStr())
  if connection.mode == connecting:
    if operation != "hello" or event["version"].getInt() != ProtocolVersion:
      raise
        newException(IOError, "Update kosmo-agent-helper on " & connection.project.host)
    let hello = event["welcome"].jsonTo(RemoteWelcome)
    connection.mode = (if hello.persistent: persistent else: direct)
    connection.diagnostic = hello.reason
    connection.lastHandle = hello.lastRunner
    return RemoteAgentEvent(kind: remoteHello, welcome: hello)
  case operation
  of "agents.list":
    RemoteAgentEvent(
      kind: remoteListing,
      project: event["project"].getStr(),
      sessions: event["sessions"].jsonTo(seq[AgentSessionSummary]),
      session: event["session"].jsonTo(AgentSession),
      generation: event["generation"].getBiggestInt().uint64,
    )
  of "agents.check":
    RemoteAgentEvent(
      kind: remoteCheck,
      changed: event["changed"].getBool(),
      generation: event["generation"].getBiggestInt().uint64,
    )
  of "agents.limits":
    RemoteAgentEvent(
      kind: remoteLimits,
      directory: event["directory"].getStr(),
      limits: event["limits"].jsonTo(AgentRateLimits),
    )
  of "agents.catalog":
    RemoteAgentEvent(
      kind: remoteCatalog,
      provider: event["provider"].jsonTo(AgentProvider),
      catalog: event["catalog"].jsonTo(AgentCatalog),
    )
  of "agents.update":
    RemoteAgentEvent(kind: remoteUpdate, update: event["update"].jsonTo(ChatUpdate))
  else:
    raise newException(IOError, "Unknown remote agent response")

iterator agentEvents*(connection: ProjectConnection): RemoteAgentEvent =
  for message in connection.receive():
    var event: RemoteAgentEvent
    try:
      event = connection.decodeEvent(message)
    except CatchableError as error:
      connection.diagnostic = error.msg
      connection.close()
      break
    yield event
    if connection.mode == disconnected:
      break
