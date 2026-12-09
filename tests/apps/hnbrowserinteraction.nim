import std/[importutils, options, os, tempfiles, unittest]

include ../../apps/hnbrowser/hnbrowser

privateAccess(HnAccount)

suite "Hacker News reader interaction":
  test "handles vote and fold links only from the comments view":
    let browser = HnBrowser(
      account: HnAccount(cookie: "user=ada&session"),
      viewer: newHtmlView(),
      comments: newHtmlView(),
      status: newSigil(""),
      votes: {"101": VoteLinks(up: HnUrl & "vote?id=101&how=up&auth=token")}.toTable,
    )
    let handler = HnLinkHandler(browser: browser)
    initResponder(handler)
    discard handler.withProtocol(HnLinks)

    for link in [vdUp.voteHref("101"), foldHref("101")]:
      check not handler
        .trySendLocal(
          tvClickedLink(),
          (textView: browser.viewer.textView(), link: link, range: TextRange()),
        )
        .get()
    check browser.account.pending.len == 0
    check "101" notin browser.collapsed

    for link in [vdUp.voteHref("101"), foldHref("101")]:
      check handler
        .trySendLocal(
          tvClickedLink(),
          (textView: browser.comments.textView(), link: link, range: TextRange()),
        )
        .get()
    check browser.account.pending.len == 1
    check "101" in browser.collapsed

  test "an anonymous front page can finish after logging in":
    const configEnv = (when defined(windows): "APPDATA" else: "XDG_CONFIG_HOME")
    let
      root = createTempDir("merenda-hn-pages-", "")
      session = root / "merenda-hn-browser" / "session"
      previousConfig = getEnv(configEnv)
      hadConfig = existsEnv(configEnv)
      loader = newUrlAssetLoader("hn-browser-test", cacheDirectory = root / "cache")
    putEnv(configEnv, root)
    defer:
      loader.close()
      if hadConfig:
        putEnv(configEnv, previousConfig)
      else:
        delEnv(configEnv)
      removeDir(root)
    let browser = HnBrowser(
      loader: loader,
      account: HnAccount(),
      stories: newArrayController(),
      loading: newSigil(true),
      status: newSigil(""),
      user: newSigil(""),
    )
    let page = "<html><body></body></html>"
    writeFile(loader.cachedAssetPath(HnUrl), page)
    let anonymous = loader.load(HnUrl)
    require anonymous.succeeded()

    let cookie = "user=ada&session"
    createDir(session.parentDir())
    writeFile(session, cookie)
    browser.account.cookie = cookie
    browser.loginDidFinish("ada", "")
    check browser.account.pending.len == 1
    browser.assetDidFinish(anonymous)
    check browser.account.signedIn
    check browser.user{} == "ada"
    check browser.loading{}
    check fileExists(session)

    browser.accountPageDidLoad(
      HnUrl, page & "<a id='me' href='user?id=ada'>ada</a>", ""
    )
    check browser.account.signedIn
    check not browser.loading{}

    browser.accountPageDidLoad(HnUrl, page, "")
    check not browser.account.signedIn
    check browser.user{}.len == 0
    check not fileExists(session)
