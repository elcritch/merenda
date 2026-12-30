## URL asset loading integration behavior.
import
  std/[
    appdirs, atomics, monotimes, nativesockets, net, os, paths, strtabs, strutils,
    tempfiles, times, unittest,
  ]
import sigils/core

import merenda/services/[backgroundprocesses, urlassets]
import merenda/foundation/urls
import merenda/nimkit/[containers, core, text, view]

const
  RepositoryRoot = currentSourcePath().parentDir.parentDir.parentDir
  TestImagePath = RepositoryRoot / "data" / "img1.png"
  TestBody = "cached asset payload"
  LargeTestBody = "asset body larger than four bytes"

type
  TestServerState = object
    port: Atomic[int]
    requestCount: Atomic[int]
    failed: Atomic[bool]
    statusCode: int
    bodyKind: int
    streaming: int
    redirectPort: int
    headerPadding: int
    holdResponse: bool
    bodyStarted: Atomic[bool]
    allowFinish: Atomic[bool]
    peerClosed: Atomic[bool]

  TestServer = ref object
    state: ptr TestServerState
    thread: Thread[ptr TestServerState]

  ThreadAssetLoad = object
    url, cache: string
    workerThreadId: int

  AssetObserver = ref object of Agent
    handle: UrlAssetHandle
    threadId: int

proc assetFinished(observer: AssetObserver, handle: UrlAssetHandle) {.slot.} =
  observer.handle = handle
  observer.threadId = getThreadId()

proc loadAssetFromThread(request: ptr ThreadAssetLoad) {.thread.} =
  let loader = newUrlAssetLoader("org.example.merenda-tests", request.cache)
  defer:
    loader.close()
  let handle = loader.load(request.url)
  if loader.waitFor(handle, 5_000) and handle.succeeded():
    request.workerThreadId = handle.result().workerThreadId

proc responseBody(state: ptr TestServerState): string =
  case state.bodyKind
  of 1:
    LargeTestBody
  of 2:
    readFile(TestImagePath)
  of 3:
    readFile(RepositoryRoot / "apps" / "fixpoint" / "fixpoint.ico")
  else:
    TestBody

proc serveOneRequest(state: ptr TestServerState) {.thread.} =
  try:
    let server = newSocket(buffered = true)
    defer:
      server.close()
    server.setSockOpt(OptReuseAddr, true)
    server.bindAddr(Port(0), "127.0.0.1")
    server.listen()
    let (_, port) = server.getLocalAddr()
    state.port.store(port.int, moRelease)

    var descriptors = @[server.getFd()]
    if nativesockets.selectRead(descriptors, 5_000) == 0:
      state.failed.store(true, moRelease)
      return

    var client: owned Socket
    server.accept(client)
    defer:
      client.close()
    while true:
      let line = client.recvLine(timeout = 2_000)
      if line.len == 0 or line == "\r\n":
        break

    discard state.requestCount.fetchAdd(1, moRelaxed)
    if state.holdResponse:
      let deadline = getMonoTime() + initDuration(seconds = 10)
      while not state.allowFinish.load(moAcquire) and getMonoTime() < deadline:
        sleep(1)
      if not state.allowFinish.load(moAcquire):
        state.failed.store(true, moRelease)
        return
    if state.redirectPort > 0:
      client.send(
        "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:" & $state.redirectPort &
          "/redirected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      )
    elif state.streaming > 0:
      client.send(
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
      )
      client.send(
        case state.streaming
        of 1: "8\r\n12345678\r\n"
        of 3: "2\r\n12\r\n3\r\n345\r\n"
        else: "1\r\nx\r\n"
      )
      state.bodyStarted.store(true, moRelease)
      let deadline = getMonoTime() + initDuration(seconds = 10)
      while not state.allowFinish.load(moAcquire) and getMonoTime() < deadline:
        var readable = @[client.getFd()]
        if nativesockets.selectRead(readable, 10) > 0:
          if client.recv(1, timeout = 100).len == 0:
            state.peerClosed.store(true, moRelease)
            return
      client.send("0\r\n\r\n")
    else:
      let
        body = state.responseBody()
        reason = if state.statusCode == 200: "OK" else: "Not Found"
        contentType =
          if state.bodyKind == 2: "image/png" else: "application/octet-stream"
        response =
          "HTTP/1.1 " & $state.statusCode & " " & reason & "\r\n" & "Content-Length: " &
          $body.len & "\r\n" & "Content-Type: " & contentType & "\r\n" & (
            if state.headerPadding > 0:
            "X-Padding: " & "a".repeat(state.headerPadding) & "\r\n"
            else: ""
          ) & "Connection: close\r\n\r\n" & body
      client.send(response)
  except OSError:
    if state.streaming > 0:
      state.peerClosed.store(true, moRelease)
    else:
      state.failed.store(true, moRelease)
  except CatchableError:
    state.failed.store(true, moRelease)

proc newTestServer(
    statusCode = 200,
    bodyKind = 0,
    streaming = 0,
    redirectPort = 0,
    holdResponse = false,
    headerPadding = 0,
): TestServer =
  result =
    TestServer(state: cast[ptr TestServerState](allocShared0(sizeof(TestServerState))))
  result.state.statusCode = statusCode
  result.state.bodyKind = bodyKind
  result.state.streaming = streaming
  result.state.redirectPort = redirectPort
  result.state.holdResponse = holdResponse
  result.state.headerPadding = headerPadding
  result.state.port.store(0, moRelaxed)
  result.state.requestCount.store(0, moRelaxed)
  result.state.failed.store(false, moRelaxed)
  createThread(result.thread, serveOneRequest, result.state)

  let deadline = getMonoTime() + initDuration(seconds = 2)
  while result.state.port.load(moAcquire) == 0 and
      not result.state.failed.load(moAcquire) and getMonoTime() < deadline:
    sleep(1)
  doAssert result.state.port.load(moAcquire) > 0, "test HTTP server did not start"

proc close(server: TestServer) =
  if server.isNil or server.state.isNil:
    return
  server.state.allowFinish.store(true, moRelease)
  server.thread.joinThread()
  deallocShared(server.state)
  server.state = nil

proc url(server: TestServer, path: string): string =
  "http://127.0.0.1:" & $server.state.port.load(moAcquire) & path

proc waitForFlag(loader: UrlAssetLoader, flag: var Atomic[bool]): bool =
  let deadline = getMonoTime() + initDuration(seconds = 5)
  while not flag.load(moAcquire) and getMonoTime() < deadline:
    discard loader.poll()
    sleep(1)
  flag.load(moAcquire)

proc partialFileCount(cache: string): int =
  # On Windows, walkFiles never matches a wildcard inside a file extension.
  for kind, path in walkDir(cache):
    if kind == pcFile and ".part-" in path.extractFilename():
      inc result

suite "URL asset loader":
  test "uses the platform application cache directory":
    let applicationIdentifier = "org.example.merenda-tests"
    check applicationIdentifier.urlAssetCacheDirectory() ==
      $(appdirs.getCacheDir(Path(applicationIdentifier)) / Path("url-assets"))
    expect ValueError:
      discard urlAssetCacheDirectory("  ")

  test "downloads on a background worker and reuses the cached asset":
    let
      cache = createTempDir("merenda-url-assets-", "")
      server = newTestServer()
      assetUrl = initUrl(server.url("/images/icon.PNG?version=1"))
      mainThreadId = getThreadId()
    defer:
      removeDir(cache)
    defer:
      server.close()

    let loader = newUrlAssetLoader("org.example.merenda-tests", cache)
    defer:
      loader.close()

    let
      handle = loader.load(assetUrl)
      duplicate = loader.load(assetUrl)
    check duplicate == handle
    check loader.pendingCount() == 1
    check loader.waitFor(handle, 5_000)
    check handle.succeeded()
    check handle.result().state == ualsReady
    check handle.result().urlValue() == assetUrl
    check handle.result().statusCode == 200
    check handle.result().mediaType == "application/octet-stream"
    check handle.result().byteLength == TestBody.len.int64
    check handle.result().workerThreadId != mainThreadId
    check not handle.result().cacheHit
    check handle.result().path.endsWith(".png")
    check readFile(handle.result().path) == TestBody
    check loader.pendingCount() == 0

    server.close()
    check server.state.isNil
    let cached = loader.load(assetUrl)
    check cached.isFinished()
    check cached.result().cacheHit
    check cached.result().workerThreadId == -1
    check cached.result().path == handle.result().path
    check cached.result().mediaType == "application/octet-stream"

  test "removes individual or all completed cache entries safely":
    let cache = createTempDir("merenda-url-assets-", "")
    defer:
      removeDir(cache)
    let loader = newUrlAssetLoader("org.example.merenda-tests", cache)
    defer:
      loader.close()
    let
      firstUrl = "https://example.test/images/first.png"
      secondUrl = initUrl("https://example.test/images/second.webp")
      firstPath = loader.cachedAssetPath(firstUrl)
      secondPath = loader.cachedAssetPath(secondUrl)
      unrelatedPath = cache / "keep-me.txt"

    writeFile(firstPath, "first")
    writeFile(firstPath & ".media-type", "image/png")
    check loader.removeCachedAsset(firstUrl)
    check not fileExists(firstPath)
    check not fileExists(firstPath & ".media-type")
    check not loader.removeCachedAsset(firstUrl)

    writeFile(firstPath, "first")
    writeFile(firstPath & ".media-type", "image/png")
    writeFile(secondPath, "second")
    writeFile(secondPath & ".media-type", "image/webp")
    writeFile(unrelatedPath, "unrelated")
    check loader.clearCachedAssets() == 2
    check not fileExists(firstPath)
    check not fileExists(secondPath)
    check fileExists(unrelatedPath)

  test "reports HTTP errors without leaving partial files":
    let
      cache = createTempDir("merenda-url-assets-", "")
      server = newTestServer(statusCode = 404)
      assetUrl = server.url("/missing.dat")
    defer:
      removeDir(cache)
    defer:
      server.close()

    let loader = newUrlAssetLoader("org.example.merenda-tests", cache)
    defer:
      loader.close()
    let handle = loader.load(assetUrl)

    check loader.waitFor(handle, 5_000)
    check handle.state() == ualsFailed
    check handle.result().statusCode == 404
    check handle.result().errorMessage.contains("404")
    check not fileExists(loader.cachedAssetPath(assetUrl))

  test "caches the final URL after a redirect with a large response header":
    let cache = createTempDir("merenda-url-redirect-", "")
    defer:
      removeDir(cache)
    let destination = newTestServer(bodyKind = 2, headerPadding = 10_000)
    defer:
      destination.close()
    let redirect = newTestServer(redirectPort = destination.state.port.load(moAcquire))
    defer:
      redirect.close()
    let loader = newUrlAssetLoader(
      "org.example.merenda-tests", cache, maximumResponseHeaderBytes = 32 * 1024
    )
    defer:
      loader.close()

    let handle = loader.load(redirect.url("/original"))
    require loader.waitFor(handle, 5_000)
    require handle.succeeded()
    check handle.result().url == redirect.url("/original")
    check handle.result().effectiveUrl == destination.url("/redirected")
    check handle.result().statusCode == 200
    check handle.result().mediaType == "image/png"
    check readFile(handle.result().path) == readFile(TestImagePath)
    let cached = loader.load(redirect.url("/original"))
    require cached.succeeded()
    check cached.result().cacheHit
    check cached.result().effectiveUrl == destination.url("/redirected")
    check loader.clearCachedAssets() == 1
    check not fileExists(handle.result().path & ".response-url")

  test "enforces the configured asset size limit":
    let
      cache = createTempDir("merenda-url-assets-", "")
      server = newTestServer(bodyKind = 1)
      assetUrl = server.url("/large.bin")
    defer:
      removeDir(cache)
    defer:
      server.close()

    let loader =
      newUrlAssetLoader("org.example.merenda-tests", cache, maximumAssetBytes = 4)
    defer:
      loader.close()
    let handle = loader.load(assetUrl)

    check loader.waitFor(handle, 5_000)
    check handle.state() == ualsFailed
    check handle.result().errorMessage.contains("4 byte limit")
    check not fileExists(loader.cachedAssetPath(assetUrl))

  test "oversized chunked responses stop before the server finishes the body":
    let cache = createTempDir("merenda-url-stream-limit-", "")
    defer:
      removeDir(cache)
    let server = newTestServer(streaming = 3)
    defer:
      server.close()
    let loader =
      newUrlAssetLoader("org.example.merenda-tests", cache, maximumAssetBytes = 4)
    defer:
      loader.close()
    let handle = loader.load(server.url("/oversized"))
    require loader.waitFor(handle, 5_000)
    check handle.state == ualsFailed
    check "4 byte limit" in handle.result().errorMessage
    check loader.waitForFlag(server.state.peerClosed)
    check not server.state.allowFinish.load(moAcquire)
    check partialFileCount(cache) == 0
    check not fileExists(loader.cachedAssetPath(server.url("/oversized")))

  test "chunked responses exactly at the byte limit are accepted":
    let cache = createTempDir("merenda-url-stream-exact-", "")
    defer:
      removeDir(cache)
    let server = newTestServer(streaming = 1)
    defer:
      server.close()
    server.state.allowFinish.store(true, moRelease)
    let loader =
      newUrlAssetLoader("org.example.merenda-tests", cache, maximumAssetBytes = 8)
    defer:
      loader.close()
    let handle = loader.load(server.url("/exact"))
    require loader.waitFor(handle, 5_000)
    require handle.succeeded()
    check handle.result().byteLength == 8
    check readFile(handle.result().path) == "12345678"
    check partialFileCount(cache) == 0

  test "download concurrency and queue capacity stay bounded through cancellation":
    let cache = createTempDir("merenda-url-queue-", "")
    defer:
      removeDir(cache)
    let first = newTestServer(streaming = 2)
    defer:
      first.close()
    let second = newTestServer(streaming = 2)
    defer:
      second.close()
    let loader = newUrlAssetLoader(
      "org.example.merenda-tests",
      cache,
      maximumConcurrentLoads = 1,
      maximumPendingLoads = 2,
    )
    defer:
      loader.close()
    let active = loader.load(first.url("/active"))
    require loader.waitForFlag(first.state.bodyStarted)
    let queued = loader.load(second.url("/queued"))
    let rejected = loader.load(second.url("/overflow"))
    check rejected.isFinished()
    check loader.pendingCount() == 2
    require loader.waitFor(rejected, 5_000)
    check rejected.state == ualsFailed
    check "queue is full" in rejected.result().errorMessage
    check second.state.requestCount.load(moAcquire) == 0
    loader.cancel(queued)
    require loader.waitFor(queued, 5_000)
    check queued.state == ualsCancelled
    check second.state.requestCount.load(moAcquire) == 0
    let replacement = loader.load(second.url("/replacement"))
    loader.cancel(active)
    require loader.waitFor(active, 5_000)
    check active.state == ualsCancelled
    check loader.waitForFlag(first.state.peerClosed)
    require loader.waitForFlag(second.state.bodyStarted)
    loader.close()
    check replacement.state == ualsCancelled
    check loader.pendingCount() == 0
    check partialFileCount(cache) == 0

  when not defined(features.merenda.chronos):
    test "a stalled stdlib download times out and releases its queue slot":
      let cache = createTempDir("merenda-url-timeout-", "")
      defer:
        removeDir(cache)
      let stalled = newTestServer(streaming = 1)
      defer:
        stalled.close()
      let next = newTestServer()
      defer:
        next.close()
      let loader = newUrlAssetLoader(
        "org.example.merenda-tests", cache, maximumConcurrentLoads = 1
      )
      defer:
        loader.close()
      let blocked = loader.load(stalled.url("/stalled"))
      require loader.waitForFlag(stalled.state.bodyStarted)
      let queued = loader.load(next.url("/queued"))
      require loader.waitFor(blocked, 5_000)
      check blocked.state == ualsFailed
      check "timed out" in blocked.result().errorMessage
      check loader.waitForFlag(stalled.state.peerClosed)
      require loader.waitFor(queued, 5_000)
      require queued.succeeded()
      check readFile(queued.result().path) == TestBody
      check partialFileCount(cache) == 0

  test "closing one loader leaves other downloads running":
    let cache = createTempDir("merenda-url-independent-loaders-", "")
    defer:
      removeDir(cache)
    let first = newTestServer(streaming = 1)
    defer:
      first.close()
    let second = newTestServer(streaming = 1)
    defer:
      second.close()
    let firstLoader = newUrlAssetLoader("org.example.merenda-tests", cache / "first")
    defer:
      firstLoader.close()
    let secondLoader = newUrlAssetLoader("org.example.merenda-tests", cache / "second")
    defer:
      secondLoader.close()

    let cancelled = firstLoader.load(first.url("/cancel"))
    let completed = secondLoader.load(second.url("/finish"))
    require firstLoader.waitForFlag(first.state.bodyStarted)
    require secondLoader.waitForFlag(second.state.bodyStarted)
    firstLoader.close()
    check cancelled.state == ualsCancelled
    check firstLoader.waitForFlag(first.state.peerClosed)
    check completed.state == ualsPending
    second.state.allowFinish.store(true, moRelease)
    require secondLoader.waitFor(completed, 5_000)
    require completed.succeeded()
    check readFile(completed.result().path) == "12345678"

  test "short-lived owners reuse the download scheduler":
    let cache = createTempDir("merenda-url-owner-threads-", "")
    defer:
      removeDir(cache)
    var workerIds: array[2, int]
    for index in 0 ..< workerIds.len:
      let server = newTestServer()
      defer:
        server.close()
      var
        request = ThreadAssetLoad(url: server.url("/asset-" & $index), cache: cache)
        owner: Thread[ptr ThreadAssetLoad]
      createThread(owner, loadAssetFromThread, addr request)
      joinThread(owner)
      require request.workerThreadId > 0
      workerIds[index] = request.workerThreadId
    check workerIds[0] == workerIds[1]

  test "normal process exit removes in-flight partial downloads":
    const childUrlVariable = "MERENDA_TEST_ASSET_SHUTDOWN_URL"
    let childUrl = getEnv(childUrlVariable)
    if childUrl.len > 0:
      let cache = getEnv("MERENDA_TEST_ASSET_SHUTDOWN_CACHE")
      let loader = newUrlAssetLoader("org.example.merenda-tests", cache)
      let handle = loader.load(childUrl)
      let deadline = getMonoTime() + initDuration(seconds = 5)
      while partialFileCount(cache) == 0 and not handle.isFinished() and
          getMonoTime() < deadline:
        discard loader.poll()
        sleep(1)
      check partialFileCount(cache) == 1
      check handle.state() == ualsPending
    else:
      let cache = createTempDir("merenda-url-exit-", "")
      defer:
        removeDir(cache)
      let server = newTestServer(streaming = 1)
      defer:
        server.close()
      let environment = newStringTable(modeCaseSensitive)
      for key, value in envPairs():
        environment[key] = value
      environment[childUrlVariable] = server.url("/stalled")
      environment["MERENDA_TEST_ASSET_SHUTDOWN_CACHE"] = cache
      let child = runBackgroundCommand(
        getAppFilename(),
        ["URL asset loader::normal process exit removes in-flight partial downloads"],
        environment = environment,
        diagnosticName = "URL asset shutdown test",
      )
      checkpoint child.output
      check child.exitCode == 0
      check partialFileCount(cache) == 0

  test "an HTML-started download shares the scheduler and closes without the event loop":
    const
      imageUrlVariable = "MERENDA_TEST_HTML_ASSET_IMAGE_URL"
      directUrlVariable = "MERENDA_TEST_HTML_ASSET_DIRECT_URL"
      cacheVariable = "MERENDA_TEST_HTML_ASSET_CACHE"
    let imageUrl = getEnv(imageUrlVariable)
    if imageUrl.len > 0:
      let
        cache = getEnv(cacheVariable)
        imageLoader = newUrlAssetLoader("org.example.merenda-tests", cache / "image")
        view =
          newHtmlView("<img src=\"" & imageUrl & "\">", urlAssetLoader = imageLoader)
      require view.waitForMarkdownParsing()
      require imageLoader.pendingCount() == 1
      let image = imageLoader.load(imageUrl)
      let deadline = getMonoTime() + initDuration(seconds = 5)
      while partialFileCount(imageLoader.cacheDirectory()) == 0 and
          not image.isFinished() and getMonoTime() < deadline:
        discard imageLoader.poll()
        sleep(1)
      require partialFileCount(imageLoader.cacheDirectory()) == 1

      let directLoader =
        newUrlAssetLoader("org.example.merenda-tests", cache / "direct")
      defer:
        directLoader.close()
      let observer = AssetObserver()
      # Use a packed slot to check the payload type across the library boundary.
      connect(directLoader, urlAssetDidFinish, observer, assetFinished(AssetObserver))
      let direct = directLoader.load(getEnv(directUrlVariable))
      require directLoader.waitFor(direct, 5_000)
      require direct.succeeded()
      check observer.handle == direct
      check observer.threadId == getThreadId()

      imageLoader.close()
      check image.state() == ualsCancelled
      check imageLoader.pendingCount() == 0
      check partialFileCount(imageLoader.cacheDirectory()) == 0
      check image.result().workerThreadId == direct.result().workerThreadId
    else:
      let cache = createTempDir("merenda-html-asset-exit-", "")
      defer:
        removeDir(cache)
      let image = newTestServer(streaming = 1)
      defer:
        image.close()
      let direct = newTestServer()
      defer:
        direct.close()
      let environment = newStringTable(modeCaseSensitive)
      for key, value in envPairs():
        environment[key] = value
      environment[imageUrlVariable] = image.url("/image.png")
      environment[directUrlVariable] = direct.url("/asset")
      environment[cacheVariable] = cache
      let child = runBackgroundCommand(
        getAppFilename(),
        [
          "URL asset loader::an HTML-started download shares the scheduler and closes without the event loop"
        ],
        environment = environment,
        timeoutMilliseconds = 15_000,
        diagnosticName = "HTML asset shutdown test",
      )
      checkpoint child.output
      check child.exitCode == 0
      check image.state.requestCount.load(moAcquire) == 1
      check direct.state.requestCount.load(moAcquire) == 1

  test "Markdown views rerender remote images after asynchronous loading":
    let
      cache = createTempDir("merenda-markdown-url-assets-", "")
      server = newTestServer(bodyKind = 2, holdResponse = true)
      secondServer = newTestServer(bodyKind = 2, holdResponse = true)
      assetUrl = server.url("/remote-image")
      secondAssetUrl = secondServer.url("/second-remote-image")
    defer:
      removeDir(cache)
    defer:
      server.close()
    defer:
      secondServer.close()

    let loader = newUrlAssetLoader("org.example.merenda-tests", cache)
    defer:
      loader.close()
    let view = newMarkdownView(
      "![Remote preview](" & assetUrl & ")\n\n" &
        "<img alt=\"HTML remote preview\" src=\"" & assetUrl & "\" />\n" &
        "<img alt=\"Second HTML remote preview\" src=\"" & secondAssetUrl & "\" />",
      urlAssetLoader = loader,
    )
    require view.waitForMarkdownParsing()
    check view.markdownParseError() == ""
    check view.urlAssetLoader() == loader
    check view.textView().attachmentPresentations().len == 0
    check loader.pendingCount() == 2
    server.state.allowFinish.store(true, moRelease)
    secondServer.state.allowFinish.store(true, moRelease)
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while loader.pendingCount() > 0 and getMonoTime() < deadline:
      discard loader.poll()
      if loader.pendingCount() > 0:
        sleep(1)
    discard loader.poll()

    check loader.pendingCount() == 0
    require view.waitForMarkdownRendering()
    let attachments = view.textView().attachmentPresentations()
    check attachments.len == 3
    check view.textView().attachmentPresentations()[0].attachment.contentType ==
      "image/png"
    check attachments[2].attachment.fileUrl == secondAssetUrl
    check server.state.requestCount.load(moAcquire) == 1
    check secondServer.state.requestCount.load(moAcquire) == 1
    check fileExists(loader.cachedAssetPath(assetUrl))
    check fileExists(loader.cachedAssetPath(secondAssetUrl))

  proc checkDeferredImage(bodyKind: int, path: string) =
    let
      cache = createTempDir("merenda-deferred-image-", "")
      server = newTestServer(bodyKind = bodyKind, holdResponse = true)
      url = server.url(path)
      loader = newUrlAssetLoader("org.example.merenda-tests", cache)
      view = newHtmlView(frame = rect(0, 0, 600, 240), urlAssetLoader = loader)
    defer:
      loader.close()
      server.close()
      removeDir(cache)
    view.defersMedia = true
    view.html =
      "<div><div>" & "<p>A paragraph before the image.</p>".repeat(90) & "<img src=\"" &
      url & "\" width=\"160\" height=\"90\"></div></div>"
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    check view.markdownRenderChunkCount() > 1
    require view.textView().attachmentPresentations().len == 1
    let storage = view.textStorage()
    let placeholderCost = view.retainedMarkdownCost().viewBytes
    check loader.pendingCount() == 0
    check server.state.requestCount.load(moAcquire) == 0

    view.scrollView().scrollToFraction(y = 1)
    let requested = getMonoTime() + initDuration(seconds = 5)
    while server.state.requestCount.load(moAcquire) == 0 and getMonoTime() < requested:
      discard view.pollMarkdownParsing()
      view.layoutSubtreeIfNeeded()
      sleep(1)
    require server.state.requestCount.load(moAcquire) == 1
    server.state.allowFinish.store(true, moRelease)
    let handle = loader.load(url)
    require loader.waitFor(handle, 5_000)
    require handle.succeeded()
    let prepared = getMonoTime() + initDuration(seconds = 5)
    while view.retainedMarkdownCost().viewBytes < placeholderCost + 16_000 and
        getMonoTime() < prepared:
      discard view.pollMarkdownParsing()
      view.layoutSubtreeIfNeeded()
      sleep(1)
    check view.retainedMarkdownCost().viewBytes >= placeholderCost + 16_000
    check view.textStorage() == storage
    check server.state.requestCount.load(moAcquire) == 1

  test "deferred images fetch near the viewport and preserve the document":
    checkDeferredImage(2, "/below-the-fold.png")

  when defined(macosx):
    test "deferred images use Image I/O for an extensionless HTTP response":
      # Only Image I/O can decode the icon, served as application/octet-stream.
      checkDeferredImage(3, "/media/42")

  test "cached assets also respect a smaller loader byte limit":
    let cache = createTempDir("merenda-url-cache-limit-", "")
    defer:
      removeDir(cache)
    let loader =
      newUrlAssetLoader("org.example.merenda-tests", cache, maximumAssetBytes = 4)
    defer:
      loader.close()
    let url = "https://example.test/large.bin"
    writeFile(loader.cachedAssetPath(url), "too large")
    let handle = loader.load(url)
    check handle.isFinished()
    check handle.state() == ualsFailed
    check "byte limit" in handle.result().errorMessage
    check loader.pendingCount() == 0

  test "validates URLs and rejects loads after closing":
    let cache = createTempDir("merenda-url-assets-", "")
    defer:
      removeDir(cache)
    let loader = newUrlAssetLoader("org.example.merenda-tests", cache)

    expect ValueError:
      discard loader.load("file:///tmp/not-a-remote-asset")
    expect ValueError:
      discard loader.load("https://")
    loader.close()
    check loader.isClosed()
    expect UrlAssetLoaderClosedError:
      discard loader.load("https://example.com/asset.png")
