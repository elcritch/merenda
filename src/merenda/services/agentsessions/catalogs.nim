## Ask a local client for the models it offers and the defaults it applies.
## Neither probe sends a prompt, starts a thread or saves a session.
import std/[json, monotimes, os, osproc, strutils, times]
when defined(posix):
  import std/posix
else:
  import std/streams
import ../backgroundprocesses
import ./[types, models, clients, codexproxy]

const
  ProbeTimeout = initDuration(seconds = 20)
  ClaudeProbeArguments* = [
    "-p", "--verbose", "--input-format", "stream-json", "--output-format",
    "stream-json", "--no-session-persistence",
  ]

type Probe = object
  process: Process
  received: string
  deadline: MonoTime

proc send(probe: var Probe, message: JsonNode) =
  let line = $message & "\n"
  when defined(posix):
    var written = 0
    while written < line.len:
      let count = posix.write(
        probe.process.inputHandle(), unsafeAddr line[written], line.len - written
      )
      if count >= 0:
        written += count
      elif errno in [EINTR, EAGAIN]:
        if getMonoTime() >= probe.deadline:
          raise newException(IOError, "The client did not read its input")
        sleep(5)
      else:
        raiseOSError(osLastError())
  else:
    probe.process.inputStream().write(line)
    probe.process.inputStream().flush()

proc receive(probe: var Probe): JsonNode =
  ## Return the next JSON line, or nil when the client exits or times out.
  var buffer: array[16_384, char]
  while true:
    let stop = probe.received.find('\n')
    if stop >= 0:
      let line = probe.received[0 ..< stop]
      probe.received.delete(0 .. stop)
      try:
        let message = parseJson(line)
        if message.kind == JObject:
          return message
      except CatchableError:
        discard
      continue
    when defined(posix):
      # Keep stderr from filling its pipe while the client starts.
      discard readAvailable(probe.process.errorHandle(), buffer)
    let count = readAvailable(probe.process.outputHandle(), buffer)
    if count > 0:
      if probe.received.len + count > MaxChatEvent:
        return nil
      let offset = probe.received.len
      probe.received.setLen(offset + count)
      copyMem(addr probe.received[offset], addr buffer[0], count)
    elif not probe.process.running() or getMonoTime() >= probe.deadline:
      return nil
    else:
      sleep(5)

proc startProbe(
    provider: AgentProvider,
    program, project, directory: string,
    args: openArray[string],
): Probe =
  result.deadline = getMonoTime() + ProbeTimeout
  result.process = startAgentProcess(provider, program, project, directory, args)

proc clientConfigured*(provider: AgentProvider, directory: string): bool =
  ## Whether the client has run with this configuration directory. Kosmo
  ## doesn't start a client to list models for a configuration it never wrote.
  case provider
  of apClaude:
    fileExists(directory / ".claude.json") or (
      directory == getHomeDir() / ".claude" and fileExists(
        getHomeDir() / ".claude.json"
      )
    )
  of apCodex:
    fileExists(directory / "config.toml") or fileExists(directory / "auth.json") or
      fileExists(directory / "models_cache.json")

proc probeClaudeCatalog*(program, project, directory: string): AgentCatalog =
  ## Read Claude Code's model list from its `initialize` control response.
  result = AgentCatalog(defaults: claudeDefaults(project, directory))
  var probe: Probe
  try:
    if not clientConfigured(apClaude, directory):
      raise newException(IOError, "Claude Code has not run with this configuration")
    probe = startProbe(apClaude, program, project, directory, ClaudeProbeArguments)
    probe.send %*{
      "type": "control_request",
      "request_id": "kosmo-catalog",
      "request": {"subtype": "initialize"},
    }
    while true:
      let message = probe.receive()
      if message.isNil:
        break
      if message{"type"}.getStr() == "control_response" and
          message{"response", "request_id"}.getStr() == "kosmo-catalog":
        let response = message{"response", "response"}
        result.models = parseClaudeModels(response)
        result.reported = result.models.len > 0
        if result.defaults.model.len == 0:
          for entry in response{"models"}.arrayItems():
            if entry{"value"}.getStr() == "default":
              result.defaults.model = entry{"resolvedModel"}.getStr()
        break
  except CatchableError:
    discard
  finally:
    releaseProcess(probe.process)
  if result.models.len == 0:
    result.models = claudeModels()

proc probeCodexCatalog*(program, project, directory: string): AgentCatalog =
  ## Read the Codex app server's `model/list` pages and configured defaults.
  const
    Initialize = 1
    ReadConfig = 2
    FirstPage = 3
  var
    pages = 0
    listed, configured: bool
  var probe: Probe
  try:
    if not clientConfigured(apCodex, directory):
      raise newException(IOError, "Codex has not run with this configuration")
    probe = startProbe(apCodex, program, project, directory, ["app-server"])
    probe.send %*{
      "method": "initialize",
      "id": Initialize,
      "params": {"clientInfo": {"name": "kosmo", "title": "Kosmo", "version": "1"}},
    }
    while not (listed and configured):
      let message = probe.receive()
      if message.isNil:
        break
      if message.hasKey("method") or not message.hasKey("id"):
        continue # Notifications and requests can't come before a thread starts.
      let
        id = message{"id"}.getInt()
        response = message{"result"}
      case id
      of Initialize:
        probe.send %*{"method": "initialized"}
        probe.send %*{"method": "config/read", "id": ReadConfig, "params": {}}
        probe.send %*{"method": "model/list", "id": FirstPage, "params": {}}
      of ReadConfig:
        configured = true
        if not response.isNil:
          result.defaults = parseCodexDefaults(response)
      elif id == FirstPage + pages:
        inc pages
        if response.isNil:
          listed = true
          continue
        result.models.add parseCodexModels(response)
        let cursor = response{"nextCursor"}.getStr()
        if cursor.len == 0 or pages >= 20:
          listed = true
        else:
          probe.send %*{
            "method": "model/list",
            "id": FirstPage + pages,
            "params": {"cursor": cursor},
          }
      else:
        discard
  except CatchableError:
    discard
  finally:
    releaseProcess(probe.process)
  result.reported = result.models.len > 0
  if result.models.len == 0:
    result.models = codexModels(fileStamp(directory / "models_cache.json"))
