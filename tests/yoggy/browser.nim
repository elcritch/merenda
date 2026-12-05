import std/[json, monotimes, os, strutils, tempfiles, times, unittest]

import merenda/nimkit
import merenda/yoggy/yoggy
import ./fixtures

proc waitUntil(app: Application, condition: proc(): bool): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    if condition():
      return true
    discard app.runForFrames(1)
    sleep(1)
  condition()

suite "Yoggy browser":
  test "searching, keyboard selection and links show documentation pages":
    let
      root = createTempDir("yoggy-browser-", "")
      library = root / "library"
    defer:
      removeDir(root)
    createDir(library / "nim")
    writeFile(library / "nim" / "index.json", $fixtureIndex())
    writeFile(library / "nim" / "db.json", $fixturePages())
    let
      app = sharedApplication()
      window = newWindow("Yoggy test", rect(0, 0, 900, 600))
      browser = newYoggyBrowser(library)
    defer:
      browser.close()
      window.close()
    window.setContentView(browser)
    browser.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(browser.searchField)
    check browser.resultTitles() == @["strutils", "tables"]

    browser.search("toupper")
    check browser.resultTitles() ==
      @["toUpperAscii(string) (strutils)", "toUpperAscii(char) (strutils)"]
    check browser.currentLocation() ==
      DocLocation(page: "strutils", fragment: "toUpperAscii,string")
    check "```nim\nfunc toUpperAscii(s: string): string\n```" in
      browser.currentMarkdown()

    # The signature sits below the fold, so opening it scrolls the page.
    check app.waitUntil(
      proc(): bool =
        browser.viewer.scrollView().contentOffset().y > 0
    )

    require window.dispatchKeyDown(
      KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord)
    )
    check browser.currentLocation().fragment == "toUpperAscii,char"

    check browser.followLink("tables#hash,Table[K,V]")
    check browser.currentLocation() ==
      DocLocation(page: "tables", fragment: "hash,Table[K,V]")
    check "proc hash[K, V](s: Table[K, V]): Hash" in browser.currentMarkdown()
    check not browser.followLink("missing#anchor")
    check browser.currentLocation().page == "tables"
