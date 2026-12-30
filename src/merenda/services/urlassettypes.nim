## URL asset handle and result types shared with NimKit clients.

from binny/native_dynlib/typeidentity import binnyDeclaredIn
import ../foundation/urls

const
  DefaultUrlAssetMaximumBytes* = 64 * 1024 * 1024 ## Default per-asset size limit.
  DefaultUrlAssetConcurrentLoads* = 4
  DefaultUrlAssetPendingLoads* = 256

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

  UrlAssetHandle* = ref object ## Stable handle for one coalesced URL request.
    xIdentifier: uint64
    xResult: UrlAssetResult

const UrlAssetExceptionSource =
  when defined(windows):
    "C:/merenda-abi/services/urlassettypes.nim"
  else:
    "/merenda-abi/services/urlassettypes.nim"

# A packaged library and its clients may compile from different source trees.
binnyDeclaredIn(UrlAssetExceptionSource):
  type
    UrlAssetPendingError* = object of CatchableError ## Raised for a pending result.
    UrlAssetLoaderClosedError* = object of CatchableError ## Raised after shutdown.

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

proc newPendingUrlAsset*(identifier: uint64, url: string): UrlAssetHandle =
  UrlAssetHandle(
    xIdentifier: identifier,
    xResult: UrlAssetResult(url: url, effectiveUrl: url, state: ualsPending),
  )

proc completeUrlAsset*(handle: UrlAssetHandle, loadResult: sink UrlAssetResult) =
  handle.xResult = loadResult

proc failUrlAsset*(handle: UrlAssetHandle, message: string) =
  handle.xResult.state = ualsFailed
  handle.xResult.errorMessage = message
