## A Hacker News account: logging in, fetching pages as the signed-in reader,
## voting and replying to comments. Requests run on a Sigils download queue on its own thread and
## report back on the owner's thread through `HnAccount`'s signals.
##
## Only the session cookie is kept between launches, in a file that only
## the user can read. The password is never stored.

import std/[monotimes, os, strutils, tables, times]

import sigils/[core, threads]

# Chronos builds have no OpenSSL, so they speak HTTPS through Chronos'
# BearSSL client, as Merenda's own downloads do.
when defined(features.merenda.chronos):
  import sigils/threadChronos
  import sigils/http/chronosDownloads

  type
    DownloadQueue = ChronosDownloadQueue
    DownloadThreadPtr = SigilChronosThreadPtr

else:
  import sigils/threadAsyncs
  import sigils/http/asyncDownloads

  type
    DownloadQueue = AsyncDownloadQueue
    DownloadThreadPtr = AsyncSigilThreadPtr

import ./parsing/account

const
  UserAgent = "Merenda HN reader"
  MaximumPageBytes = 8 * 1024 * 1024
  HnMaximumResponseHeaderBytes* = 32 * 1024

type
  RequestKind = enum
    rkLogin
    rkPage
    rkVote
    rkReplyForm ## The reply page, for the form's hidden fields.
    rkReply

  PendingRequest = object
    kind: RequestKind
    url, itemId: string
    storyId, text: string ## The thread and the text of a reply.
    direction: VoteDirection
    session: uint64
    status: int
    location, cookies, body: string

  HnAccount* = ref object of Agent
    thread: DownloadThreadPtr
    queue: AgentProxy[DownloadQueue]
    cookie: string
    nextId, session: uint64
    pending: Table[uint64, PendingRequest]
    closing: bool

proc sessionPath(): string =
  # Keep the original directory so signed-in readers stay signed in.
  getConfigDir() / "merenda-hn-browser" / "session"

proc loadSession(): string =
  try:
    result = readFile(sessionPath()).strip()
  except IOError:
    discard

proc saveSession(cookie: string) =
  ## Write the cookie readable only by the user, in a folder only they can
  ## open, so it is never readable by others even for a moment.
  let path = sessionPath()
  createDir(path.parentDir())
  setFilePermissions(path.parentDir(), {fpUserRead, fpUserWrite, fpUserExec})
  writeFile(path, "")
  setFilePermissions(path, {fpUserRead, fpUserWrite})
  writeFile(path, cookie)

proc user*(account: HnAccount): string =
  ## The signed-in account's name, or empty.
  account.cookie.sessionUser()

proc signedIn*(account: HnAccount): bool =
  account.cookie.len > 0

proc accountDidLogIn*(account: HnAccount, user, error: string) {.signal.}
  ## A login finished: `user` is signed in, or `error` says why not.

proc accountDidFetchPage*(
  account: HnAccount, requestId: uint64, url, html, error: string
) {.signal.}

proc accountDidVote*(
  account: HnAccount, id: string, direction: VoteDirection, error: string
) {.signal.}

proc accountDidReply*(account: HnAccount, parentId, storyId, error: string) {.signal.}
  ## A reply to comment `parentId` on story `storyId` was posted, or `error`
  ## says why not.

proc submitRequest(
  account: HnAccount, id: uint64, url: string, options: DownloadOptions
) {.signal.}

proc closeQueue(account: HnAccount) {.signal.}
proc cancelRequest(account: HnAccount, requestId: uint64) {.signal.}

# Responses arrive in order for each request: headers, body chunks, then the
# finish.

proc receiveHeaders(
    account: HnAccount, id: uint64, status: int, headers: Table[string, string]
) {.slot.} =
  account.pending.withValue(id, request):
    request.status = status
    request.location = headers.getOrDefault("location")
    request.cookies = headers.getOrDefault("set-cookie")

proc receiveData(account: HnAccount, id: uint64, data: string) {.slot.} =
  if not account.closing:
    account.pending.withValue(id, request):
      request.body.add data

proc finishLogin(account: HnAccount, request: PendingRequest, error: string) =
  var error = error
  if error.len > 0:
    error = "Could not reach Hacker News: " & error
  else:
    let cookie = sessionCookie(request.cookies.split('\n'))
    if cookie.len == 0:
      error = loginFailure(request.body)
    else:
      account.cookie = cookie
      inc account.session
      try:
        saveSession(cookie)
      except CatchableError as failure:
        error = "Logged in, but could not save the session: " & failure.msg
  emit account.accountDidLogIn(account.user(), error)

proc send(
  account: HnAccount,
  request: sink PendingRequest,
  cookie: string,
  form = "",
  reportRedirects = false,
): uint64 {.discardable.}

proc postReply(account: HnAccount, request: PendingRequest, error: string): string =
  ## Post the reply with the fields of the reply page `request` fetched.
  ## The error that stops it, if any.
  if error.len > 0:
    return "Could not reach Hacker News: " & error
  let fields = request.body.replyFormFields()
  if request.status div 100 != 2 or fields.len == 0:
    return "Hacker News did not offer a reply form. Log in again to reply."
  discard account.send(
    PendingRequest(
      kind: rkReply,
      url: CommentPostUrl,
      itemId: request.itemId,
      storyId: request.storyId,
    ),
    account.cookie,
    form = fields.replyForm(request.text),
    reportRedirects = true,
  )

proc finishRequest(account: HnAccount, id: uint64, error: string) {.slot.} =
  var request: PendingRequest
  if not account.pending.pop(id, request):
    return
  if account.closing or request.session != account.session:
    return
  case request.kind
  of rkLogin:
    account.finishLogin(request, error)
  of rkPage:
    var error = error
    if error.len == 0 and request.status div 100 != 2:
      error = "Hacker News answered " & $request.status
    emit account.accountDidFetchPage(
      id, request.url, (if error.len == 0: request.body else: ""), error
    )
  of rkVote:
    var error = error
    if error.len > 0:
      error = "Could not reach Hacker News: " & error
    # A vote that counts redirects back to the page; one that does not, such
    # as with an expired token, answers with a page that explains why.
    elif request.status div 100 != 3 or request.location.startsWith("login"):
      error = "Hacker News did not take the vote."
    emit account.accountDidVote(request.itemId, request.direction, error)
  of rkReplyForm:
    let error = account.postReply(request, error)
    if error.len > 0:
      emit account.accountDidReply(request.itemId, request.storyId, error)
  of rkReply:
    var error = error
    if error.len > 0:
      error = "Could not reach Hacker News: " & error
    # A reply that posts redirects back to the thread, as a vote does.
    elif request.status div 100 != 3 or request.location.startsWith("login"):
      error = request.body.replyFailure()
    emit account.accountDidReply(request.itemId, request.storyId, error)

proc send(
    account: HnAccount,
    request: sink PendingRequest,
    cookie: string,
    form = "",
    reportRedirects = false,
): uint64 {.discardable.} =
  if account.closing:
    return
  var options = DownloadOptions(
    headers: @[("User-Agent", UserAgent)],
    reportRedirects: reportRedirects,
    maxResponseHeadersSize: HnMaximumResponseHeaderBytes,
  )
  if cookie.len > 0:
    options.headers.add ("Cookie", cookie)
  if form.len > 0:
    options.httpMethod = dmPost
    options.body = form
    options.headers.add ("Content-Type", "application/x-www-form-urlencoded")
  inc account.nextId
  request.session = account.session
  let url = request.url
  result = account.nextId
  account.pending[result] = move request
  emit account.submitRequest(result, url, options)

proc newHnAccount*(): HnAccount =
  ## An account signed in with the session saved by an earlier launch, if any.
  startLocalThreadDefault()
  result = HnAccount(cookie: loadSession())
  result.thread =
    when defined(features.merenda.chronos):
      newSigilChronosThread()
    else:
      newSigilAsyncThread()
  result.thread.start()
  var queue =
    when defined(features.merenda.chronos):
      newChronosDownloadQueue(maxBody = MaximumPageBytes)
    else:
      newAsyncDownloadQueue(maxBody = MaximumPageBytes)
  result.queue = queue.moveToThread(result.thread)
  connectThreaded(result, submitRequest, result.queue, enqueueRequest)
  connectThreaded(result, closeQueue, result.queue, closeDownloads)
  connectThreaded(result, cancelRequest, result.queue, cancelDownload)
  connectThreaded(result.queue, downloadHeaders, result, HnAccount.receiveHeaders())
  connectThreaded(result.queue, downloadData, result, HnAccount.receiveData())
  connectThreaded(result.queue, downloadFinished, result, HnAccount.finishRequest())

proc logIn*(account: HnAccount, name, password: string) =
  ## Hacker News answers a login that worked with a redirect that sets the
  ## session cookie, so the redirect is reported, not followed.
  account.send(
    PendingRequest(kind: rkLogin, url: LoginUrl),
    cookie = "",
    form = loginForm(name, password),
    reportRedirects = true,
  )

proc logOut*(account: HnAccount) =
  ## Forget the session here. Hacker News ends it when it expires.
  account.cookie = ""
  inc account.session
  try:
    removeFile(sessionPath())
  except OSError:
    discard

proc fetchPage*(account: HnAccount, url: string): uint64 {.discardable.} =
  ## Fetch a Hacker News page as the signed-in reader, so it carries the
  ## reader's vote links.
  account.send(PendingRequest(kind: rkPage, url: url), account.cookie)

proc cancelPage*(account: HnAccount, requestId: uint64) =
  if requestId in account.pending and account.pending[requestId].kind == rkPage:
    account.pending.del(requestId)
    emit account.cancelRequest(requestId)

proc vote*(account: HnAccount, id, url: string, direction: VoteDirection) =
  account.send(
    PendingRequest(kind: rkVote, url: url, itemId: id, direction: direction),
    account.cookie,
    reportRedirects = true,
  )

proc reply*(account: HnAccount, parentId, storyId, text: string) =
  ## Reply to comment `parentId` on story `storyId`. Hacker News wants a
  ## token from the reply page, so fetch that first, then post the form.
  account.send(
    PendingRequest(
      kind: rkReplyForm,
      url: replyUrl(parentId, storyId),
      itemId: parentId,
      storyId: storyId,
      text: text,
    ),
    account.cookie,
  )

proc close*(account: HnAccount) =
  if account.thread.isNil or account.closing:
    return
  account.closing = true
  emit account.closeQueue()
  # Let cancellation finish on the worker's dispatcher. Keep the wait bounded
  # because the stdlib backend cannot interrupt a blocking DNS lookup.
  let deadline = getMonoTime() + initDuration(milliseconds = 500)
  while account.pending.len > 0 and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    if account.pending.len > 0:
      sleep(1)
  account.queue.disconnect(downloadHeaders, account)
  account.queue.disconnect(downloadData, account)
  account.queue.disconnect(downloadFinished, account)
  account.queue = nil
  # Draining delivers the close and Release even when stop wins the wake race.
  account.thread.stop(drain = true)
  account.thread.join()
  account.thread = nil
  account.pending.clear()
