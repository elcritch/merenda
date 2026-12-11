## Yoggy: a native documentation browser, starting with Nim's API docs.

when not defined(features.merenda.yoggy):
  {.
    error: """
Yoggy requires the "yoggy" feature. Enable it with Atlas:

  atlas install -tuk --features:yoggy
"""
  .}

import std/[os, strutils]

import merenda/nimkit as nimkit
import merenda/nimkit/text/htmlmarkdown
import ./browser
import ./docsets/devdocs

export browser, devdocs, htmlmarkdown

const
  YoggyIconPng = staticRead("yoggy-icon.png")
  YoggyVersion* = "0.1.0"
  YoggyUsage* =
    """
Yoggy - browse API documentation.

Usage:
  yoggy [query]              open the browser, optionally searching for query
  yoggy --install slug...    download documentation sets: nimony, or DevDocs
                             sets such as nim or python~3.12
  yoggy --list               list installed documentation sets
  yoggy --help | --version

Documentation sets are stored in """ &
    defaultYoggyLibraryDirectory() & "\n"

proc runYoggy*(query = "", libraryDirectory = defaultYoggyLibraryDirectory()) =
  ## Open a Yoggy window, downloading the selected language's documentation
  ## when it is not installed yet.
  let
    app = nimkit.sharedApplication()
    window = nimkit.newWindow("Yoggy", nimkit.rect(120, 90, 1100, 760))
    browser = newYoggyBrowser(libraryDirectory)
  app.icon = nimkit.newImageResourceFromData(YoggyIconPng, name = "yoggy-icon")
  discard app.showWindow(window, browser, browser.searchField)
  browser.applyReaderTheme()
  if query.len > 0:
    browser.search(query)
  if not browser.languageInstalled():
    browser.selectLanguage(browser.language())
  app.run()
  browser.close()

proc installFromCommandLine(slugs: openArray[string]): int =
  for slug in slugs:
    stdout.write "Installing " & slug & "… "
    stdout.flushFile()
    let outcome = installDocSource(slug)
    if outcome.error.len > 0:
      echo "failed"
      stderr.writeLine outcome.error
      result = 1
    else:
      echo outcome.docSet.entries.len, " entries"

proc runYoggyMain*() =
  ## Dispatch Yoggy's command line.
  let arguments = commandLineParams()
  if arguments.len > 0 and arguments[0] in ["-h", "--help"]:
    echo YoggyUsage
  elif arguments.len > 0 and arguments[0] in ["-v", "--version"]:
    echo YoggyVersion
  elif arguments.len > 0 and arguments[0] == "--install":
    if arguments.len == 1:
      stderr.writeLine "yoggy --install needs a documentation set name, such as nim"
      quit(1)
    quit(installFromCommandLine(arguments[1 .. ^1]))
  elif arguments.len > 0 and arguments[0] == "--list":
    for docSet in loadDocLibrary():
      echo docSet.slug, "\t", docSet.name, " ", docSet.release
  elif arguments.len > 0 and arguments[0].startsWith("-"):
    stderr.writeLine "unknown option " & arguments[0] & "\n\n" & YoggyUsage
    quit(1)
  else:
    runYoggy(arguments.join(" "))

when isMainModule:
  runYoggyMain()
