import std/[json, monotimes, os, strutils, tempfiles, times, unittest]

import merenda/nimkit
import yoggy/browser
import yoggy/docsets/devdocs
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
  test "the color mode button switches between light and dark reader themes":
    let root = createTempDir("yoggy-color-mode-", "")
    defer:
      removeDir(root)
    let browser = newYoggyBrowser(root / "library")
    defer:
      browser.close()
    browser.readerTheme = "solarized-dark.toml"
    require browser.usesDarkReaderTheme()
    browser.toggleColorMode()
    check browser.readerTheme == "solarized-light.toml"
    check not browser.usesDarkReaderTheme()
    browser.toggleColorMode()
    check browser.readerTheme == "solarized-dark.toml"

    # A theme without a light counterpart switches to GitHub's light theme.
    browser.readerTheme = "dracula.toml"
    require browser.usesDarkReaderTheme()
    browser.toggleColorMode()
    check browser.readerTheme == "gitHub-light.toml"

  test "searching, keyboard selection and links show documentation pages":
    let
      root = createTempDir("yoggy-browser-", "")
      library = root / "library"
    defer:
      removeDir(root)
    createDir(library / "nim")
    writeFile(library / "nim" / "index.json", $fixtureIndex())
    var pages = fixturePages()
    pages["tut1"] = %"<h1>Nim Tutorial</h1><h2 id=\"generics\">Generics</h2>"
    writeFile(library / "nim" / "db.json", $pages)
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
    check browser.language() == "nim"
    check browser.resultTitles() == @["strutils", "tables"]
    check browser.viewer.scrollView().controlScrollMultiplier ==
      YoggyControlScrollMultiplier
    check browser.sectionBox.controlScrollRows == int(YoggyControlScrollMultiplier)
    check browser.currentLocation() == DocLocation(page: "index")

    browser.search("toupper")
    check browser.resultTitles() == @["toUpperAscii(string)", "toUpperAscii(char)"]
    check browser.resultModules() == @["strutils", "strutils"]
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
    # Website links to pages the set installs, such as the tutorials, stay here.
    check browser.followLink("https://nim-lang.org/docs/tut1.html#generics")
    check browser.currentLocation() == DocLocation(page: "tut1", fragment: "generics")
    check browser.followLink("tables#hash,Table[K,V]")

    # Typing in the section box narrows the page's sections; Return opens one.
    browser.search("toupper")
    check browser.sectionTitles() == @["std/strutils", "Procs"]
    let sections = browser.sectionBox
    require window.makeFirstResponder(sections)
    check window.dispatchTextInput("pro")
    check sections.numberOfItems() == 1
    check sections.popupOpen()
    browser.viewer.scrollView().contentOffset = initPoint(0, 0)
    require window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check sections.stringValue() == "Procs"
    check app.waitUntil(
      proc(): bool =
        browser.viewer.scrollView().contentOffset().y > 0
    )

  test "choosing a language searches its guides and opens headings below the fold":
    let
      root = createTempDir("yoggy-languages-", "")
      guides = root / "guides"
      library = root / "library"
    defer:
      removeDir(root)
    createDir(library / "nim")
    writeFile(library / "nim" / "index.json", $fixtureIndex())
    writeFile(library / "nim" / "db.json", $fixturePages())
    writeFixtureGuides(guides)
    require installMarkdownDocs(
      docSource("nimony"),
      library,
      listingUrl = (guides / "listing.json").fileUrl(),
      rawUrl = guides.fileUrl(),
    ).error.len == 0
    let
      app = sharedApplication()
      window = newWindow("Yoggy test", rect(0, 0, 900, 600))
      browser = newYoggyBrowser(library)
    defer:
      browser.close()
      window.close()
    window.setContentView(browser)
    browser.layoutSubtreeIfNeeded()

    browser.selectLanguage("nimony")
    check browser.currentLocation() == DocLocation(page: "index")
    check not browser.busy()
    browser.search("tables")
    # Only the chosen language is searched.
    check browser.resultModules()[0] == "Standard Library Guide"
    check "tables" notin browser.resultModules()
    check browser.currentLocation() == DocLocation(page: "stdlib", fragment: "tables")
    # The heading sits sixty paragraphs down, past the same word in body text.
    check app.waitUntil(
      proc(): bool =
        browser.viewer.scrollView().contentOffset().y > 400
    )
