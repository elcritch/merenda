## A Hacker News account: logging in, fetching pages as the signed-in reader
## and voting. Requests run on a background worker and report back on the
## owner's thread through `HnAccount`'s signals.
##
## Only the session cookie is kept between launches, in a file that only
## the user can read. The password is never stored.

import std/[os, strutils]

import sigils/[core, threadProxies, threads]

# Chronos builds have no OpenSSL, so they speak HTTPS through Chronos'
# BearSSL client, as Merenda's own downloads do.
when defined(features.merenda.chronos):
  import chronos
  import chronos/apps/http/httpclient
else:
  import sigils/http/stdlibClient

import merenda/foundation/backgroundworkers

import ./parsing/account

const
  UserAgent = "Merenda HN reader"
  RequestTimeout = 20_000 ## Milliseconds.

type
  HnAccountWorker = ref object of AgentActor

  HnAccount* = ref object of Agent
    worker: AgentProxy[HnAccountWorker]
    cookie: string

proc sessionPath(): string =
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

type HnResponse = object
  status: int
  location: string
  cookies: seq[string] ## Each `Set-Cookie` header.
  body: string

const FormType = "application/x-www-form-urlencoded"

when defined(features.merenda.chronos):
  proc fetchAsync(url, cookie: string, form: string): Future[HnResponse] {.async.} =
    var headers = @[("User-Agent", UserAgent)]
    if cookie.len > 0:
      headers.add ("Cookie", cookie)
    if form.len > 0:
      headers.add ("Content-Type", FormType)
    let session = HttpSessionRef.new(
      flags = {HttpClientFlag.NewConnectionAlways},
      connectTimeout = chronos.milliseconds(RequestTimeout),
      headersTimeout = chronos.milliseconds(RequestTimeout),
    )
    try:
      let request = HttpClientRequestRef.new(
        session,
        url,
        meth = (if form.len > 0: MethodPost else: MethodGet),
        headers = headers,
        body = form.toOpenArrayByte(0, form.high),
      ).valueOr:
        raise newException(ValueError, error)
      try:
        # `send` reports a redirect instead of following it.
        let response = await request.send()
        try:
          result.status = response.status
          result.location = response.headers.getString("location")
          result.cookies = response.headers.getList("set-cookie")
          result.body = bytesToString(await response.getBodyBytes())
        finally:
          await response.closeWait()
      finally:
        await request.closeWait()
    finally:
      await session.closeWait()

  proc fetch(url, cookie: string, form = ""): HnResponse =
    ## Requests `url`, posting `form` when given. Hacker News answers a
    ## login or vote that worked with a redirect, so redirects are reported,
    ## not followed.
    waitFor fetchAsync(url, cookie, form)

else:
  proc fetch(url, cookie: string, form = ""): HnResponse =
    ## Requests `url`, posting `form` when given. Hacker News answers a
    ## login or vote that worked with a redirect, so redirects are reported,
    ## not followed.
    let http =
      newHttpClient(userAgent = UserAgent, maxRedirects = 0, timeout = RequestTimeout)
    defer:
      http.close()
    if cookie.len > 0:
      http.headers["Cookie"] = cookie
    if form.len > 0:
      http.headers["Content-Type"] = FormType
    let response =
      http.request(url, (if form.len > 0: HttpPost else: HttpGet), body = form)
    result.status = response.code.int
    result.location = response.headers.getOrDefault("location")
    if response.headers.hasKey("set-cookie"):
      result.cookies = seq[string](response.headers["set-cookie"])
    result.body = response.body

# Worker requests and results

proc requestLogin(
  worker: AgentProxy[HnAccountWorker], account, password: string
) {.signal.}

proc requestPage(worker: AgentProxy[HnAccountWorker], url, cookie: string) {.signal.}
proc requestVote(
  worker: AgentProxy[HnAccountWorker], id, url, cookie: string, direction: VoteDirection
) {.signal.}

proc loginFinished(worker: HnAccountWorker, cookie, error: string) {.signal.}
proc pageFetched(worker: HnAccountWorker, url, html, error: string) {.signal.}
proc voteFinished(
  worker: HnAccountWorker, id: string, direction: VoteDirection, error: string
) {.signal.}

proc requestLogin(worker: HnAccountWorker, account, password: string) {.slot.} =
  var cookie, error: string
  try:
    let response = fetch(LoginUrl, "", form = loginForm(account, password))
    cookie = sessionCookie(response.cookies)
    if cookie.len == 0:
      error = loginFailure(response.body)
  except CatchableError as failure:
    error = "Could not reach Hacker News: " & failure.msg
  emit worker.loginFinished(cookie, error)

proc requestPage(worker: HnAccountWorker, url, cookie: string) {.slot.} =
  var html, error: string
  try:
    let response = fetch(url, cookie)
    if response.status div 100 == 2:
      html = response.body
    else:
      error = "Hacker News answered " & $response.status
  except CatchableError as failure:
    error = failure.msg
  emit worker.pageFetched(url, html, error)

proc requestVote(
    worker: HnAccountWorker, id, url, cookie: string, direction: VoteDirection
) {.slot.} =
  var error: string
  try:
    let response = fetch(url, cookie)
    # A vote that counts redirects back to the page; one that does not, such
    # as with an expired token, answers with a page that explains why.
    if response.status div 100 != 3 or response.location.startsWith("login"):
      error = "Hacker News did not take the vote."
  except CatchableError as failure:
    error = "Could not reach Hacker News: " & failure.msg
  emit worker.voteFinished(id, direction, error)

# Account

proc accountDidLogIn*(account: HnAccount, user, error: string) {.signal.}
  ## A login finished: `user` is signed in, or `error` says why not.

proc accountDidFetchPage*(account: HnAccount, url, html, error: string) {.signal.}
proc accountDidVote*(
  account: HnAccount, id: string, direction: VoteDirection, error: string
) {.signal.}

proc relayLogin(account: HnAccount, cookie, error: string) {.slot.} =
  var error = error
  if cookie.len > 0:
    account.cookie = cookie
    try:
      saveSession(cookie)
    except CatchableError as failure:
      error = "Logged in, but could not save the session: " & failure.msg
  emit account.accountDidLogIn(cookie.sessionUser(), error)

proc relayPage(account: HnAccount, url, html, error: string) {.slot.} =
  emit account.accountDidFetchPage(url, html, error)

proc relayVote(
    account: HnAccount, id: string, direction: VoteDirection, error: string
) {.slot.} =
  emit account.accountDidVote(id, direction, error)

proc newHnAccount*(): HnAccount =
  ## An account signed in with the session saved by an earlier launch, if any.
  startLocalThreadDefault()
  result = HnAccount(cookie: loadSession())
  var worker = HnAccountWorker()
  result.worker = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result.worker, requestLogin, result.worker, requestLogin)
  connectThreaded(result.worker, requestPage, result.worker, requestPage)
  connectThreaded(result.worker, requestVote, result.worker, requestVote)
  connectThreaded(result.worker, loginFinished, result, HnAccount.relayLogin())
  connectThreaded(result.worker, pageFetched, result, HnAccount.relayPage())
  connectThreaded(result.worker, voteFinished, result, HnAccount.relayVote())

proc user*(account: HnAccount): string =
  ## The signed-in account's name, or empty.
  account.cookie.sessionUser()

proc signedIn*(account: HnAccount): bool =
  account.cookie.len > 0

proc logIn*(account: HnAccount, name, password: string) =
  emit account.worker.requestLogin(name, password)

proc logOut*(account: HnAccount) =
  ## Forget the session here. Hacker News ends it when it expires.
  account.cookie = ""
  try:
    removeFile(sessionPath())
  except OSError:
    discard

proc fetchPage*(account: HnAccount, url: string) =
  ## Fetch a Hacker News page as the signed-in reader, so it carries the
  ## reader's vote links.
  emit account.worker.requestPage(url, account.cookie)

proc vote*(account: HnAccount, id, url: string, direction: VoteDirection) =
  emit account.worker.requestVote(id, url, account.cookie, direction)

proc close*(account: HnAccount) =
  if account.worker.isNil:
    return
  account.worker.disconnect(loginFinished, account)
  account.worker.disconnect(pageFetched, account)
  account.worker.disconnect(voteFinished, account)
  account.worker = nil
