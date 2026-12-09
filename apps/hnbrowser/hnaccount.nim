## A Hacker News account: logging in, fetching pages as the signed-in reader
## and voting. Requests run on a background worker and report back on the
## owner's thread through `HnAccount`'s signals.
##
## Only the session cookie is kept between launches, in a file that only
## the user can read. The password is never stored.

import std/[os, strutils]

import sigils/[core, threadProxies, threads]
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

proc client(cookie: string): HttpClient =
  ## A client that reports redirects instead of following them: Hacker News
  ## answers a login or vote that worked with a redirect.
  result =
    newHttpClient(userAgent = UserAgent, maxRedirects = 0, timeout = RequestTimeout)
  if cookie.len > 0:
    result.headers["Cookie"] = cookie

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
    let http = client("")
    defer:
      http.close()
    http.headers["Content-Type"] = "application/x-www-form-urlencoded"
    let response = http.request(LoginUrl, HttpPost, body = loginForm(account, password))
    if response.headers.hasKey("set-cookie"):
      cookie = sessionCookie(seq[string](response.headers["set-cookie"]))
    if cookie.len == 0:
      error = loginFailure(response.body)
  except CatchableError as failure:
    error = "Could not reach Hacker News: " & failure.msg
  emit worker.loginFinished(cookie, error)

proc requestPage(worker: HnAccountWorker, url, cookie: string) {.slot.} =
  var html, error: string
  try:
    let http = client(cookie)
    defer:
      http.close()
    let response = http.request(url)
    if response.code.is2xx:
      html = response.body
    else:
      error = "Hacker News answered " & response.status
  except CatchableError as failure:
    error = failure.msg
  emit worker.pageFetched(url, html, error)

proc requestVote(
    worker: HnAccountWorker, id, url, cookie: string, direction: VoteDirection
) {.slot.} =
  var error: string
  try:
    let http = client(cookie)
    defer:
      http.close()
    let response = http.request(url)
    # A vote that counts redirects back to the page; one that does not, such
    # as with an expired token, answers with a page that explains why.
    if not response.code.is3xx or
        response.headers.getOrDefault("location").startsWith("login"):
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
