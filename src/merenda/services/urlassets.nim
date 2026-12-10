## Asynchronous URL-backed assets cached in the platform application cache.

import std/[appdirs, locks, monotimes, os, paths, strutils, tables, tempfiles, times]
import crunchy/[common, sha256]
import sigils/[core, threads]

import ../foundation/urls

const merendaUrlAssetBackend {.strdefine.} =
  when defined(features.merenda.chronos): "chronos" else: "async"

when merendaUrlAssetBackend == "chronos":
  when not defined(features.merenda.chronos):
    {.
      error: "the Chronos URL asset backend requires Merenda's Atlas 'chronos' feature"
    .}
  import sigils/threadChronos
  import sigils/http/chronosDownloads

  type
    DownloadQueue = ChronosDownloadQueue
    DownloadThreadPtr = SigilChronosThreadPtr

  template newDownloadQueue(maxActive, maxPending, maxBody: int): DownloadQueue =
    newChronosDownloadQueue(maxActive, maxPending, maxBody)

elif merendaUrlAssetBackend == "async":
  import std/asyncdispatch
  import sigils/threadAsyncs
  import sigils/http/asyncDownloads

  type
    DownloadQueue = AsyncDownloadQueue
    DownloadThreadPtr = AsyncSigilThreadPtr

  template newDownloadQueue(maxActive, maxPending, maxBody: int): DownloadQueue =
    newAsyncDownloadQueue(maxActive, maxPending, maxBody)

else:
  {.error: "merendaUrlAssetBackend must be 'async' or 'chronos'".}

const
  DefaultUrlAssetMaximumBytes* = 64 * 1024 * 1024 ## Default per-asset size limit.
  DefaultUrlAssetConcurrentLoads* = 4
  DefaultUrlAssetPendingLoads* = 256
  UrlAssetCacheDirectoryName = "url-assets"

type
  UrlAssetLoadState* = enum ## Current state of a URL asset request.
    ualsPending ## The worker has not completed the request.
    ualsReady ## The asset is available at `UrlAssetResult.path`.
    ualsFailed ## The request or cache write failed.
    ualsCancelled ## The request was cancelled before completion.

  UrlAssetResult* = object ## Completed URL asset request details.
    url*: string ## Requested HTTP or HTTPS URL.
    effectiveUrl*: string ## Final URL after redirects.
    path*: string ## Cached file path when `state` is `ualsReady`.
    mediaType*: string ## Normalized response media type or URL-derived fallback.
    state*: UrlAssetLoadState ## Final request state.
    statusCode*: int ## HTTP status, or zero if no response was received.
    byteLength*: int64 ## Size of the ready cached file in bytes.
    cacheHit*: bool ## Whether an existing cache file satisfied the request.
    errorMessage*: string ## Failure or cancellation details, if any.
    workerThreadId*: int ## Worker thread ID, or `-1` for an immediate cache hit.

  UrlAssetPendingError* = object of CatchableError ## Raised for a pending result.
  UrlAssetLoaderClosedError* = object of CatchableError ## Raised after shutdown.

  UrlAssetHandle* = ref object ## Stable handle for one coalesced URL request.
    xIdentifier: uint64
    xResult: UrlAssetResult

  UrlAssetDownload = object
    targetPath, temporaryPath: string
    file: File
    loadResult: UrlAssetResult
    when merendaUrlAssetBackend == "async":
      lastProgress: MonoTime

  UrlAssetWorker = ref object of AgentActor
    queue: DownloadQueue
    requests: OrderedTable[uint64, UrlAssetDownload]
    maximumAssetBytes, maximumConcurrentLoads, maximumPendingLoads: int
    maximumResponseHeaderBytes: Natural
    closing: bool
    when merendaUrlAssetBackend == "async":
      watching: bool

  UrlAssetLoader* = ref object of Agent ## Reusable URL downloader and disk cache.
    xWorker: AgentProxy[UrlAssetWorker]
    xWorkerClosed: bool
    xCacheDirectory: string
    xMaximumAssetBytes, xMaximumConcurrentLoads, xMaximumPendingLoads: int
    xMaximumResponseHeaderBytes: Natural
    xActive: Table[uint64, UrlAssetHandle]
    xActiveUrls: Table[string, UrlAssetHandle]
    xNextIdentifier: uint64
    xClosed: bool

  UrlAssetDownloadLifetime = object

var
  urlAssetDownloadLock: Lock
  urlAssetDownloadThread: DownloadThreadPtr
  urlAssetPartialFiles: Table[string, File]

# The scheduler owns the open files until the module guard joins it.
let workerPartialFiles = addr urlAssetPartialFiles
initLock(urlAssetDownloadLock)

proc sharedDownloadThread(): DownloadThreadPtr =
  withLock urlAssetDownloadLock:
    if urlAssetDownloadThread.isNil:
      let thread =
        when merendaUrlAssetBackend == "chronos":
          newSigilChronosThread()
        else:
          newSigilAsyncThread()
      thread.start()
      urlAssetDownloadThread = thread
    result = urlAssetDownloadThread

proc validateUrlAssetUrl(url: string): urls.Url =
  if url.len == 0:
    raise newException(ValueError, "URL asset URL cannot be empty")
  result = initUrl(url)
  if not result.isHttpUrl():
    raise newException(ValueError, "URL asset URL must use HTTP or HTTPS: " & url)

func safeAssetExtension(url: urls.Url): string =
  let extension = url.pathExtension()
  if extension.len notin 1 .. 15:
    return
  for character in extension:
    if not character.isAlphaNumeric:
      return
  "." & extension

proc urlAssetFileName(url: string): string =
  let parsedUrl = url.validateUrlAssetUrl()
  sha256(url).toHex() & parsedUrl.safeAssetExtension()

func urlAssetMetadataPath(path: string): string =
  path & ".media-type"

func urlAssetResponseUrlPath(path: string): string =
  path & ".response-url"

proc cachedUrlAssetResponseUrl(url, path: string): string =
  let metadataPath = path.urlAssetResponseUrlPath()
  if fileExists(metadataPath):
    try:
      let candidate = readFile(metadataPath)
      discard candidate.validateUrlAssetUrl()
      return candidate
    except CatchableError:
      discard
  url

proc cachedUrlAssetMediaType(url, path: string): string =
  let metadataPath = path.urlAssetMetadataPath()
  if fileExists(metadataPath):
    try:
      result = readFile(metadataPath).normalizedMediaType()
    except OSError:
      discard
  if result.len == 0:
    result = initUrl(url).mediaType()

proc urlAssetCacheDirectory*(applicationIdentifier: string): string =
  ## Return the platform cache directory used for one application's URL assets.
  ##
  ## This follows `std/appdirs`: LocalAppData on Windows, Library/Caches on
  ## macOS, and XDG_CACHE_HOME (or ~/.cache) on Linux and BSD.
  if applicationIdentifier.strip().len == 0:
    raise newException(ValueError, "application identifier cannot be empty")
  $(appdirs.getCacheDir(Path(applicationIdentifier)) / Path(UrlAssetCacheDirectoryName))

func identifier*(handle: UrlAssetHandle): uint64 =
  ## Return the request identifier, or zero for a nil handle.
  if not handle.isNil:
    result = handle.xIdentifier

func state*(handle: UrlAssetHandle): UrlAssetLoadState =
  ## Return the handle's current load state.
  if not handle.isNil:
    result = handle.xResult.state

func isFinished*(handle: UrlAssetHandle): bool =
  ## Return whether the request reached a terminal state.
  not handle.isNil and handle.xResult.state != ualsPending

func succeeded*(handle: UrlAssetHandle): bool =
  ## Return whether the asset is ready in the disk cache.
  not handle.isNil and handle.xResult.state == ualsReady

func result*(handle: UrlAssetHandle): lent UrlAssetResult =
  ## Return the completed load result, or raise while the load is pending.
  if handle.isNil or not handle.isFinished():
    raise newException(UrlAssetPendingError, "URL asset has not finished loading")
  handle.xResult

func urlValue*(loadResult: UrlAssetResult): urls.Url =
  ## Return the requested location as a parsed Foundation URL.
  initUrl(loadResult.url)

proc cacheDirectory*(loader: UrlAssetLoader): string =
  ## Return the loader's absolute cache directory.
  if not loader.isNil:
    result = loader.xCacheDirectory

func maximumAssetBytes*(loader: UrlAssetLoader): int =
  ## Return the maximum response size accepted for one asset.
  if not loader.isNil:
    result = loader.xMaximumAssetBytes

func isClosed*(loader: UrlAssetLoader): bool =
  ## Return whether the worker has been shut down.
  loader.isNil or loader.xClosed

func pendingCount*(loader: UrlAssetLoader): int =
  ## Return the number of distinct in-flight URLs.
  if not loader.isNil:
    result = loader.xActive.len

proc cachedAssetPath*(loader: UrlAssetLoader, url: string): string =
  ## Return the deterministic cache path for `url` without loading it.
  if loader.isNil:
    raise newException(UrlAssetLoaderClosedError, "URL asset loader is nil")
  loader.xCacheDirectory / url.urlAssetFileName()

proc cachedAssetPath*(loader: UrlAssetLoader, url: urls.Url): string =
  ## Return the deterministic cache path for a parsed `url` without loading it.
  loader.cachedAssetPath(url.absoluteString())

func urlAssetCacheBaseName(fileName: string): string =
  var candidate = fileName
  if candidate.endsWith(".media-type"):
    candidate.setLen(candidate.len - ".media-type".len)
  elif candidate.endsWith(".response-url"):
    candidate.setLen(candidate.len - ".response-url".len)
  if candidate.len < 64:
    return
  for character in candidate[0 ..< 64]:
    if character notin {'0' .. '9', 'a' .. 'f', 'A' .. 'F'}:
      return
  if candidate.len > 64:
    if candidate[64] != '.' or candidate.len notin 66 .. 80:
      return
    for character in candidate[65 .. ^1]:
      if not character.isAlphaNumeric:
        return
  candidate

proc removeCachedAssetFiles(path: string): bool =
  for candidate in [path, path.urlAssetMetadataPath(), path.urlAssetResponseUrlPath()]:
    if fileExists(candidate):
      removeFile(candidate)
      result = true

proc removeCachedAsset*(loader: UrlAssetLoader, url: string): bool =
  ## Remove the cached file and media-type metadata for one completed asset.
  ##
  ## An in-flight asset is left alone and returns false, so its worker cannot
  ## race a cache deletion. This does not invalidate handles already returned.
  if loader.isNil:
    raise newException(UrlAssetLoaderClosedError, "URL asset loader is nil")
  discard url.validateUrlAssetUrl()
  if url in loader.xActiveUrls:
    return
  removeCachedAssetFiles(loader.cachedAssetPath(url))

proc removeCachedAsset*(loader: UrlAssetLoader, url: urls.Url): bool =
  ## Remove one completed asset addressed by a parsed URL.
  loader.removeCachedAsset(url.absoluteString())

proc clearCachedAssets*(loader: UrlAssetLoader): int {.discardable.} =
  ## Remove completed URL assets owned by this loader's cache directory.
  ##
  ## Only deterministic URL asset names are touched. Unrelated files and
  ## in-flight assets remain intact. The result is the number of asset entries
  ## removed; a data file and its metadata count as one entry.
  if loader.isNil:
    raise newException(UrlAssetLoaderClosedError, "URL asset loader is nil")
  if not dirExists(loader.xCacheDirectory):
    return

  var paths = initTable[string, bool]()
  for kind, path in walkDir(loader.xCacheDirectory):
    if kind != pcFile:
      continue
    let baseName = path.extractFilename().urlAssetCacheBaseName()
    if baseName.len > 0:
      paths[loader.xCacheDirectory / baseName] = true

  for path in paths.keys:
    var active = false
    for url in loader.xActiveUrls.keys:
      if loader.cachedAssetPath(url) == path:
        active = true
        break
    if not active and removeCachedAssetFiles(path):
      inc result

proc storeUrlAsset(download: var UrlAssetDownload) =
  let path = download.targetPath
  if fileExists(path):
    download.loadResult.cacheHit = true
    download.loadResult.byteLength = getFileSize(path)
    download.loadResult.effectiveUrl =
      cachedUrlAssetResponseUrl(download.loadResult.url, path)
    download.loadResult.mediaType =
      cachedUrlAssetMediaType(download.loadResult.effectiveUrl, path)
  else:
    if getFileSize(download.temporaryPath) != download.loadResult.byteLength:
      raise newException(IOError, "Unable to finish writing URL asset")
    if download.loadResult.mediaType.len > 0:
      try:
        writeFile(path.urlAssetMetadataPath(), download.loadResult.mediaType)
      except OSError:
        discard
    if download.loadResult.effectiveUrl != download.loadResult.url:
      writeFile(path.urlAssetResponseUrlPath(), download.loadResult.effectiveUrl)
    moveFile(download.temporaryPath, path)
  download.loadResult.path = path
  download.loadResult.state = ualsReady

proc removePartialAsset(path: string) =
  if fileExists(path):
    try:
      removeFile(path)
    except OSError:
      discard

proc urlAssetLoadFinished(
  worker: UrlAssetWorker, identifier: uint64, loadResult: UrlAssetResult
) {.signal.}

proc notifyLoadFinished(
    worker: UrlAssetWorker, identifier: uint64, loadResult: UrlAssetResult
) {.raises: [].} =
  try:
    emit worker.urlAssetLoadFinished(identifier, loadResult)
  except Exception:
    discard

proc executeUrlAssetLoad(
  worker: AgentProxy[UrlAssetWorker], identifier: uint64, url, path: string
) {.signal.}

proc cancelUrlAssetLoad(
  worker: AgentProxy[UrlAssetWorker], identifier: uint64
) {.signal.}

proc closeUrlAssetWorker(worker: AgentProxy[UrlAssetWorker]) {.signal.}
proc urlAssetWorkerDidClose(worker: UrlAssetWorker) {.signal.}

proc notifyWorkerClosed(worker: UrlAssetWorker) {.raises: [].} =
  try:
    emit worker.urlAssetWorkerDidClose()
  except Exception:
    discard

proc receiveResponseUrl(
    worker: UrlAssetWorker, identifier: uint64, url: string
) {.slot.} =
  if identifier in worker.requests:
    worker.requests[identifier].loadResult.effectiveUrl = url

proc receiveHeaders(
    worker: UrlAssetWorker,
    identifier: uint64,
    status: int,
    headers: Table[string, string],
) {.slot.} =
  var abort: bool
  if identifier in worker.requests:
    template download(): untyped =
      worker.requests[identifier]

    when merendaUrlAssetBackend == "async":
      download.lastProgress = getMonoTime()
    download.loadResult.statusCode = status
    download.loadResult.mediaType =
      headers.getOrDefault("content-type").normalizedMediaType()
    if download.loadResult.mediaType.len == 0:
      download.loadResult.mediaType =
        initUrl(download.loadResult.effectiveUrl).mediaType()
    if status notin 200 .. 299:
      download.loadResult.errorMessage = "HTTP request returned status " & $status
      abort = true
    else:
      try:
        let path = download.targetPath
        let directory = path.parentDir()
        createDir(directory)
        (download.file, download.temporaryPath) =
          createTempFile(path.extractFilename() & ".part-", "", directory)
        workerPartialFiles[][download.temporaryPath] = download.file
      except CatchableError as error:
        download.loadResult.errorMessage = error.msg
        abort = true
  if abort:
    worker.queue.cancelDownload(identifier)

proc receiveData(worker: UrlAssetWorker, identifier: uint64, data: string) {.slot.} =
  var abort: bool
  if identifier in worker.requests:
    template download(): untyped =
      worker.requests[identifier]

    if download.loadResult.errorMessage.len == 0 and data.len > 0:
      try:
        if download.file.writeBuffer(unsafeAddr data[0], data.len) != data.len:
          raise newException(IOError, "Unable to write URL asset")
        download.loadResult.byteLength += data.len
        when merendaUrlAssetBackend == "async":
          download.lastProgress = getMonoTime()
      except IOError as error:
        download.loadResult.errorMessage = error.msg
        abort = true
  if abort:
    worker.queue.cancelDownload(identifier)

proc finishDownload(
    worker: UrlAssetWorker, identifier: uint64, error: string
) {.slot.} =
  var download: UrlAssetDownload
  if not worker.requests.pop(identifier, download):
    return
  try:
    if not download.file.isNil:
      download.file.close()
    if download.loadResult.errorMessage.len == 0:
      case error
      of "":
        download.storeUrlAsset()
      of DownloadCancelled:
        download.loadResult.state = ualsCancelled
        download.loadResult.errorMessage = "URL asset load was cancelled"
      of DownloadBodyTooLarge:
        download.loadResult.errorMessage =
          "URL asset exceeds the " & $worker.maximumAssetBytes & " byte limit"
      else:
        download.loadResult.errorMessage = error
  except Defect:
    raise
  except Exception as error:
    # std/os.moveFile exposes Exception in its effect contract.
    download.loadResult.errorMessage = error.msg
  finally:
    if download.temporaryPath.len > 0:
      removePartialAsset(download.temporaryPath)
      workerPartialFiles[].del(download.temporaryPath)
  if download.loadResult.state != ualsReady:
    download.loadResult.byteLength = 0
  worker.notifyLoadFinished(identifier, download.loadResult)
  if worker.closing and worker.requests.len == 0:
    worker.queue = nil
    worker.notifyWorkerClosed()

when merendaUrlAssetBackend == "async":
  proc watchDownloadProgress(worker: UrlAssetWorker) {.async.} =
    worker.watching = true
    defer:
      worker.watching = false
    while not worker.closing and worker.requests.len > 0:
      let now = getMonoTime()
      var
        active = 0
        expired: seq[uint64]
      # Sigils starts work in order. Queued requests get their own deadline once
      # an active slot becomes available.
      for identifier, download in worker.requests.mpairs:
        if active == worker.maximumConcurrentLoads:
          break
        inc active
        if download.lastProgress == default(MonoTime):
          download.lastProgress = now
        elif download.loadResult.errorMessage.len == 0:
          # Sigils reports progress only for the final response. Allow a full
          # read interval per hop before applying the body idle deadline.
          let seconds =
            if download.loadResult.statusCode == 0:
              (MaxDownloadRedirects + 1) * 3
            else:
              3
          if now - download.lastProgress >= initDuration(seconds = seconds):
            download.loadResult.errorMessage = "URL asset download timed out"
            expired.add(identifier)
      for identifier in expired:
        worker.queue.cancelDownload(identifier)
      await sleepAsync(250)

proc executeUrlAssetLoad(
    worker: UrlAssetWorker, identifier: uint64, url, path: string
) {.slot.} =
  if worker.queue.isNil:
    worker.queue = newDownloadQueue(
      maxActive = worker.maximumConcurrentLoads,
      maxPending = worker.maximumPendingLoads,
      maxBody = worker.maximumAssetBytes,
    )
    # Consume chunks where the queue runs so only terminal results cross to the UI.
    connect(worker.queue, downloadResponseUrl, worker, receiveResponseUrl)
    connect(worker.queue, downloadHeaders, worker, receiveHeaders)
    connect(worker.queue, downloadData, worker, receiveData)
    connect(worker.queue, downloadFinished, worker, finishDownload)
  worker.requests[identifier] = UrlAssetDownload(
    targetPath: path,
    loadResult: UrlAssetResult(
      url: url, effectiveUrl: url, state: ualsFailed, workerThreadId: getThreadId()
    ),
  )
  worker.queue.enqueueRequest(
    identifier,
    url,
    DownloadOptions(maxResponseHeadersSize: worker.maximumResponseHeaderBytes),
  )
  when merendaUrlAssetBackend == "async":
    if not worker.watching:
      asyncCheck worker.watchDownloadProgress()

proc cancelUrlAssetLoad(worker: UrlAssetWorker, identifier: uint64) {.slot.} =
  worker.queue.cancelDownload(identifier)

proc closeUrlAssetWorker(worker: UrlAssetWorker) {.slot.} =
  worker.closing = true
  if worker.requests.len == 0:
    worker.queue = nil
    worker.notifyWorkerClosed()
  else:
    worker.queue.closeDownloads()

proc urlAssetDidFinish*(loader: UrlAssetLoader, handle: UrlAssetHandle) {.signal.}
  ## Emitted on the owning thread for ready, failed, and cancelled loads.

proc completeUrlAssetLoad(
    loader: UrlAssetLoader, identifier: uint64, loadResult: UrlAssetResult
) {.slot.} =
  if identifier notin loader.xActive:
    return
  let handle = loader.xActive[identifier]
  loader.xActive.del(identifier)
  if loadResult.url in loader.xActiveUrls and
      loader.xActiveUrls[loadResult.url] == handle:
    loader.xActiveUrls.del(loadResult.url)
  handle.xResult = loadResult
  emit loader.urlAssetDidFinish(handle)

proc completeUrlAssetWorkerClose(loader: UrlAssetLoader) {.slot.} =
  loader.xWorkerClosed = true

proc startUrlAssetWorker(loader: UrlAssetLoader) =
  var worker = UrlAssetWorker(
    maximumAssetBytes: loader.xMaximumAssetBytes,
    maximumConcurrentLoads: loader.xMaximumConcurrentLoads,
    maximumPendingLoads: loader.xMaximumPendingLoads,
    maximumResponseHeaderBytes: loader.xMaximumResponseHeaderBytes,
  )
  loader.xWorker = worker.moveToThread(sharedDownloadThread())
  connectThreaded(
    loader.xWorker,
    executeUrlAssetLoad,
    loader.xWorker,
    UrlAssetWorker.executeUrlAssetLoad(),
  )
  connectThreaded(
    loader.xWorker,
    cancelUrlAssetLoad,
    loader.xWorker,
    UrlAssetWorker.cancelUrlAssetLoad(),
  )
  connectThreaded(
    loader.xWorker,
    closeUrlAssetWorker,
    loader.xWorker,
    UrlAssetWorker.closeUrlAssetWorker(),
  )
  connectThreaded(
    loader.xWorker, urlAssetLoadFinished, loader, UrlAssetLoader.completeUrlAssetLoad()
  )
  connectThreaded(
    loader.xWorker,
    urlAssetWorkerDidClose,
    loader,
    UrlAssetLoader.completeUrlAssetWorkerClose(),
  )

proc newUrlAssetLoader*(
    applicationIdentifier: string,
    cacheDirectory = "",
    maximumAssetBytes: Positive = DefaultUrlAssetMaximumBytes,
    maximumConcurrentLoads: Positive = DefaultUrlAssetConcurrentLoads,
    maximumPendingLoads: Positive = DefaultUrlAssetPendingLoads,
    maximumResponseHeaderBytes: Natural = 0,
): UrlAssetLoader =
  ## Start a reusable background loader for one application's URL assets.
  ## Responses stream to disk in bounded chunks and stop at the byte limit.
  ## `maximumPendingLoads` bounds active plus queued requests; duplicate URLs share
  ## one request. Concurrent network transfers are limited independently.
  ## Chronos uses its default header limit when `maximumResponseHeaderBytes` is zero.
  ##
  ## By default, files are stored beneath the platform application cache. Pass
  ## `cacheDirectory` to override that location, primarily for tests or tools.
  let resolvedCacheDirectory =
    if cacheDirectory.len > 0:
      absolutePath(cacheDirectory)
    else:
      applicationIdentifier.urlAssetCacheDirectory()
  createDir(resolvedCacheDirectory)
  startLocalThreadDefault()
  result = UrlAssetLoader(
    xCacheDirectory: resolvedCacheDirectory,
    xMaximumAssetBytes: maximumAssetBytes,
    xMaximumConcurrentLoads: maximumConcurrentLoads,
    xMaximumPendingLoads: maximumPendingLoads,
    xMaximumResponseHeaderBytes: maximumResponseHeaderBytes,
    xActive: initTable[uint64, UrlAssetHandle](),
    xActiveUrls: initTable[string, UrlAssetHandle](),
  )

proc load*(loader: UrlAssetLoader, url: string): UrlAssetHandle {.discardable.} =
  ## Load `url`, reusing an existing cached file or in-flight request.
  if loader.isNil or loader.xClosed:
    raise newException(UrlAssetLoaderClosedError, "URL asset loader is closed")
  discard url.validateUrlAssetUrl()
  if url in loader.xActiveUrls:
    return loader.xActiveUrls[url]

  inc loader.xNextIdentifier
  let path = loader.cachedAssetPath(url)
  result = UrlAssetHandle(
    xIdentifier: loader.xNextIdentifier,
    xResult: UrlAssetResult(url: url, effectiveUrl: url, state: ualsPending),
  )
  if fileExists(path) and getFileSize(path) > loader.xMaximumAssetBytes:
    result.xResult.state = ualsFailed
    result.xResult.errorMessage =
      "Cached URL asset exceeds the " & $loader.xMaximumAssetBytes & " byte limit"
    emit loader.urlAssetDidFinish(result)
  elif fileExists(path):
    let effectiveUrl = cachedUrlAssetResponseUrl(url, path)
    result.xResult = UrlAssetResult(
      url: url,
      effectiveUrl: effectiveUrl,
      path: path,
      mediaType: cachedUrlAssetMediaType(effectiveUrl, path),
      state: ualsReady,
      byteLength: getFileSize(path),
      cacheHit: true,
      workerThreadId: -1,
    )
    emit loader.urlAssetDidFinish(result)
  elif loader.xActive.len >= loader.xMaximumPendingLoads:
    # Bound handles and cross-thread messages before enqueuing worker work.
    result.xResult.state = ualsFailed
    result.xResult.errorMessage = "URL asset request queue is full"
    emit loader.urlAssetDidFinish(result)
  else:
    if loader.xWorker.isNil:
      loader.startUrlAssetWorker()
    loader.xActive[result.xIdentifier] = result
    loader.xActiveUrls[url] = result
    emit loader.xWorker.executeUrlAssetLoad(result.xIdentifier, url, path)

proc load*(loader: UrlAssetLoader, url: urls.Url): UrlAssetHandle {.discardable.} =
  ## Load a parsed HTTP or HTTPS URL.
  loader.load(url.absoluteString())

proc cancel*(loader: UrlAssetLoader, handle: UrlAssetHandle) =
  ## Cancel an in-flight load. Coalesced callers share the same handle.
  if loader.isNil or loader.xClosed or handle.isNil or handle.isFinished():
    return
  if handle.xIdentifier in loader.xActive and
      loader.xActive[handle.xIdentifier] == handle:
    emit loader.xWorker.cancelUrlAssetLoad(handle.xIdentifier)

proc poll*(loader: UrlAssetLoader): int {.discardable.} =
  ## Deliver worker results on the loader's owning thread.
  if not loader.isNil:
    getCurrentSigilThread().pollAll(NonBlocking)

proc waitFor*(
    loader: UrlAssetLoader,
    handle: UrlAssetHandle,
    timeoutMilliseconds: Natural = 30_000,
): bool {.discardable.} =
  ## Poll until `handle` finishes or the timeout expires.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while not handle.isFinished() and getMonoTime() < deadline:
    discard loader.poll()
    if not handle.isFinished():
      sleep(1)
  discard loader.poll()
  handle.isFinished()

proc close*(loader: UrlAssetLoader) =
  ## Cancel pending loads and wait for active workers to release their files.
  if loader.isNil or loader.xClosed:
    return
  loader.xClosed = true
  if not loader.xWorker.isNil:
    emit loader.xWorker.closeUrlAssetWorker()
    while not loader.xWorkerClosed:
      discard loader.poll()
      if not loader.xWorkerClosed:
        sleep(1)
    loader.xWorker = nil

proc `=destroy`(lifetime: UrlAssetDownloadLifetime) {.raises: [].} =
  withLock urlAssetDownloadLock:
    if not urlAssetDownloadThread.isNil:
      try:
        urlAssetDownloadThread.stop()
        urlAssetDownloadThread.join()
        for path, file in urlAssetPartialFiles.pairs:
          file.close()
          removePartialAsset(path)
        urlAssetPartialFiles.clear()
      except Exception:
        discard

var urlAssetDownloadLifetime {.used.}: UrlAssetDownloadLifetime
