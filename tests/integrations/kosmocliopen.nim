## Process-local transport coverage for Kosmo CLI open requests.

import std/[atomics, json, monotimes, os, tempfiles, times, unittest]

import sigils/[core, threads]

import merenda/kosmo/cliopen

const ClientValueCapacity = 2048

type CliClientState = object
  path: array[ClientValueCapacity, char]
  diffText: array[ClientValueCapacity, char]
  workingDirectory: array[ClientValueCapacity, char]
  endpoint: array[ClientValueCapacity, char]
  registry: array[ClientValueCapacity, char]
  origin: array[ClientValueCapacity, char]
  sshHost: array[ClientValueCapacity, char]
  showsDiff: bool
  opensStdin: bool
  eventKind: KosmoCliRequestKind
  addsPaths: bool
  delivered: Atomic[bool]
  errorCount: Atomic[int]
  done: Atomic[bool]

proc store(value: string, buffer: var array[ClientValueCapacity, char]) =
  doAssert value.len < buffer.len
  for index, character in value:
    buffer[index] = character

proc load(buffer: ptr array[ClientValueCapacity, char]): string =
  $cast[cstring](addr buffer[][0])

proc sendOpenRequest(state: ptr CliClientState) {.thread.} =
  try:
    let response =
      if state.sshHost[0] != '\0':
        attachTmuxInRunningKosmo(
          state.path.addr.load(),
          state.sshHost.addr.load(),
          preferredEndpoint = state.endpoint.addr.load(),
          originWindow = state.origin.addr.load(),
          registryDirectory = state.registry.addr.load(),
        )
      elif state.eventKind in {kcrClaudeEvent, kcrCodexEvent}:
        sendAgentEventToRunningKosmo(
          state.eventKind,
          state.diffText.addr.load(),
          preferredEndpoint = state.endpoint.addr.load(),
          originWindow = state.origin.addr.load(),
          registryDirectory = state.registry.addr.load(),
        )
      elif state.opensStdin:
        openStdinInRunningKosmo(
          state.path.addr.load(),
          state.diffText.addr.load(),
          state.workingDirectory.addr.load(),
          preferredEndpoint = state.endpoint.addr.load(),
          originWindow = state.origin.addr.load(),
          registryDirectory = state.registry.addr.load(),
        )
      elif state.showsDiff:
        showDiffInRunningKosmo(
          state.diffText.addr.load(),
          state.workingDirectory.addr.load(),
          preferredEndpoint = state.endpoint.addr.load(),
          originWindow = state.origin.addr.load(),
          registryDirectory = state.registry.addr.load(),
        )
      else:
        openInRunningKosmo(
          [state.path.addr.load()],
          preferredEndpoint = state.endpoint.addr.load(),
          originWindow = state.origin.addr.load(),
          registryDirectory = state.registry.addr.load(),
          add = state.addsPaths,
        )
    state.delivered.store(response.delivered, moRelease)
    state.errorCount.store(response.errors.len, moRelease)
  except CatchableError:
    state.errorCount.store(-1, moRelease)
  state.done.store(true, moRelease)

proc requestWhilePumping(
    path, endpoint, registry: string,
    origin = "",
    sshHost = "",
    diffText = "",
    workingDirectory = "",
    showsDiff = false,
    opensStdin = false,
    eventKind = kcrOpenPaths,
    addsPaths = false,
): tuple[delivered: bool, errorCount: int] =
  let state = cast[ptr CliClientState](allocShared0(sizeof(CliClientState)))
  defer:
    deallocShared(state)
  path.store(state.path)
  diffText.store(state.diffText)
  workingDirectory.store(state.workingDirectory)
  endpoint.store(state.endpoint)
  registry.store(state.registry)
  origin.store(state.origin)
  sshHost.store(state.sshHost)
  state.showsDiff = showsDiff
  state.opensStdin = opensStdin
  state.eventKind = eventKind
  state.addsPaths = addsPaths
  var thread: Thread[ptr CliClientState]
  createThread(thread, sendOpenRequest, state)
  let deadline = getMonoTime() + initDuration(seconds = 5)
  while not state.done.load(moAcquire) and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    sleep(1)
  check state.done.load(moAcquire)
  thread.joinThread()
  result = (
    delivered: state.delivered.load(moAcquire),
    errorCount: state.errorCount.load(moAcquire),
  )

suite "Kosmo CLI open transport":
  test "an SSH tmux request preserves its origin and optional session name":
    let registry = createTempDir("kosmo-tmux-transport-", "")
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()
    for session in ["figdraw", ""]:
      let response = requestWhilePumping(
        session, server.endpointPath(), registry, origin = "source", sshHost = "me@dev"
      )
      require response.delivered and response.errorCount == 0
      require received.len > 0
      check received[^1].kind == kcrAttachTmux
      check received[^1].originWindow == "source"
      check received[^1].tmuxSession == session
      check received[^1].sshHost == "me@dev"

  test "source position syntax including Nim diagnostic spaces survives transport":
    let registry = createTempDir("kosmo-location-transport-", "")
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()
    for suffix in [":2", ":2:4", "(2)", "(2,4)", "(2, 4)"]:
      let target = registry / ("source.nim" & suffix)
      let response = requestWhilePumping(target, server.endpointPath(), registry)
      check response.delivered
      check response.errorCount == 0
      require received.len > 0
      check received[^1].paths == @[target]

  test "stdin preserves text name and originating window across transport":
    let registry = createTempDir("kosmo-stdin-transport-", "")
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()
    let response = requestWhilePumping(
      "output.log",
      server.endpointPath(),
      registry,
      origin = "stdin-window",
      diffText = "hello λ\nworld\n",
      workingDirectory = registry,
      opensStdin = true,
    )
    check response.delivered
    check response.errorCount == 0
    require received.len == 1
    check received[0].kind == kcrOpenStdin
    check received[0].stdinName == "output.log"
    check received[0].stdinText == "hello λ\nworld\n"
    check received[0].originWindow == "stdin-window"

  test "Claude and Codex hook events survive transport":
    let registry = createTempDir("kosmo-claude-transport-", "")
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()
    let event = """{"hook_event_name":"Stop","session_id":"s"}"""
    let response = requestWhilePumping(
      "", server.endpointPath(), registry, diffText = event, eventKind = kcrClaudeEvent
    )
    check response.delivered
    check response.errorCount == 0
    require received.len == 1
    check received[0].kind == kcrClaudeEvent
    check received[0].claudeEvent == event
    let codex = requestWhilePumping(
      "", server.endpointPath(), registry, diffText = event, eventKind = kcrCodexEvent
    )
    check codex.delivered and codex.errorCount == 0
    require received.len == 2
    check received[1].kind == kcrCodexEvent
    check received[1].agentEvent == event and received[1].claudeEvent.len == 0

  test "Claude Code hook events give up quickly on an unresponsive process":
    let registry = createTempDir("kosmo-claude-timeout-", "")
    defer:
      removeDir(registry)
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()
    # Without pumping this thread's event loop, the server never answers.
    let started = getMonoTime()
    let response = sendClaudeEventToRunningKosmo(
      """{"hook_event_name":"Stop"}""",
      preferredEndpoint = server.endpointPath(),
      registryDirectory = registry,
      timeoutMilliseconds = 200,
    )
    let elapsed = getMonoTime() - started
    # The request connected and then timed out waiting for a confirmation.
    check response.delivered
    check response.errors == @["Kosmo did not confirm the CLI open request"]
    check elapsed >= initDuration(milliseconds = 150)
    check elapsed < initDuration(seconds = 1)

  test "authenticated requests reach the newest responsive process":
    let
      registry = createTempDir("merenda-kosmo-cli-registry-", "")
      target = registry / "notes with spaces.md"
    defer:
      removeDir(registry)
    var
      firstRequests: seq[KosmoCliOpenRequest]
      secondRequests: seq[KosmoCliOpenRequest]
    let first = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        firstRequests.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      first.close()
    let second = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        secondRequests.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      second.close()

    let response = requestWhilePumping(target, "", registry)
    check response.delivered
    check response.errorCount == 0
    check firstRequests.len == 0
    require secondRequests.len == 1
    check secondRequests[0].paths == @[target]
    check secondRequests[0].originWindow.len == 0

    let staleEndpoint = readFile(second.endpointPath())
    second.close()
    writeFile(registry / "current.json", staleEndpoint)
    let fallback = requestWhilePumping(target, "", registry)
    check fallback.delivered
    check fallback.errorCount == 0
    require firstRequests.len == 1
    check firstRequests[0].paths == @[target]

  test "add mode survives CLI transport":
    let
      registry = createTempDir("merenda-kosmo-cli-add-transport-", "")
      target = registry / "project"
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()

    let response =
      requestWhilePumping(target, server.endpointPath(), registry, addsPaths = true)
    check response.delivered
    check response.errorCount == 0
    require received.len == 1
    check received[0].add
    check received[0].paths == @[target]

  test "an embedded-terminal endpoint takes precedence over the newest process":
    let
      registry = createTempDir("merenda-kosmo-cli-origin-", "")
      target = registry / "terminal-target.nim"
    defer:
      removeDir(registry)
    var
      firstOrigin: string
      secondRequests: int
    let first = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        firstOrigin = request.originWindow
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      first.close()
    let second = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        inc secondRequests
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      second.close()

    let response = requestWhilePumping(
      target, first.endpointPath(), registry, origin = "owning-window"
    )
    check response.delivered
    check firstOrigin == "owning-window"
    check secondRequests == 0

  test "piped diffs preserve their content directory and origin window":
    let
      registry = createTempDir("merenda-kosmo-cli-diff-", "")
      diffText = "diff --git a/a.nim b/a.nim\n@@ -1 +1 @@\n-old\n+new\n"
    defer:
      removeDir(registry)
    var received: seq[KosmoCliOpenRequest]
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        received.add request
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      server.close()

    let response = requestWhilePumping(
      "",
      server.endpointPath(),
      registry,
      origin = "diff-window",
      diffText = diffText,
      workingDirectory = registry,
      showsDiff = true,
    )
    check response.delivered
    check response.errorCount == 0
    require received.len == 1
    check received[0].kind == kcrShowDiff
    check received[0].paths.len == 0
    check received[0].diffText == diffText
    check received[0].workingDirectory == registry
    check received[0].originWindow == "diff-window"

  test "wrong credentials are rejected and endpoint files are removed on close":
    let registry = createTempDir("merenda-kosmo-cli-auth-", "")
    defer:
      removeDir(registry)
    var requestCount: int
    let server = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        discard request
        inc requestCount
        KosmoCliOpenResponse(),
      registry,
    )
    let endpointPath = server.endpointPath()
    let badEndpointPath = registry / "bad-endpoint.json"
    var endpoint = parseJson(readFile(endpointPath))
    endpoint["token"] = %"incorrect-authentication-token"
    writeFile(badEndpointPath, $endpoint)
    let emptyRegistry = createTempDir("merenda-kosmo-cli-empty-", "")
    defer:
      removeDir(emptyRegistry)

    let response =
      requestWhilePumping(registry / "rejected.nim", badEndpointPath, emptyRegistry)
    check not response.delivered
    check requestCount == 0
    server.close()
    check not fileExists(endpointPath)
    check not fileExists(registry / "current.json")

  test "handler failures are delivered without trying another process":
    let
      registry = createTempDir("merenda-kosmo-cli-handler-", "")
      target = registry / "handler-error.nim"
    defer:
      removeDir(registry)
    var fallbackRequests: int
    let fallback = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        discard request
        inc fallbackRequests
        KosmoCliOpenResponse(),
      registry,
    )
    defer:
      fallback.close()
    let failing = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        discard request
        raise newException(IOError, "open failed"),
      registry,
    )
    defer:
      failing.close()

    let response = requestWhilePumping(target, "", registry)
    check response.delivered
    check response.errorCount == 1
    check fallbackRequests == 0
