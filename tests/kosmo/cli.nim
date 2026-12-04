## Kosmo standalone command-line handling shared by the Kosmo test runner.
import std/[os, strutils, tempfiles, unittest]

import merenda/kosmo/cli

suite "Kosmo command line":
  test "stdin file names are distinct from paths and reject conflicting modes":
    let parsed = parseKosmoCommandLine(@["--file:log"])
    check parsed.stdinName == "stdin.log"
    check parsed.paths.len == 0
    check parsed.errors.len == 0
    for args in [
      @["--file"],
      @["--file:"],
      @["--file:log", "--diff"],
      @["--file:log", "other.txt"],
      @["--file:../txt"],
      @["--file:txt", "--file:log"],
    ]:
      check parseKosmoCommandLine(args).errors.len > 0

  test "tmux consumes session and SSH destination and rejects competing startup modes":
    let parsed = parseKosmoCommandLine(["--ssh", "me@dev", "--tmux", "my session"])
    check parsed.errors.len == 0
    check parsed.paths.len == 0
    check parsed.tmuxSession == "my session"
    check parsed.sshHost == "me@dev"
    for args in [
      @["--tmux"], @["--tmux", "--ssh", "me@dev"], @["--ssh", "me@dev", "--tmux"]
    ]:
      let fresh = parseKosmoCommandLine(args)
      check fresh.errors.len == 0
      check fresh.tmux and fresh.tmuxSession.len == 0
      check fresh.sshHost == (if args.len == 1: "" else: "me@dev")
    for args in [
      @["--tmux", "--tmux"],
      @["--tmux", "--ssh"],
      @["--tmux", "--diff"],
      @["--ssh", "dev"],
      @["--tmux", "s", "--diff"],
      @["--tmux", "s", "file"],
      @["--tmux", "s", "--ssh"],
    ]:
      check parseKosmoCommandLine(args).errors.len > 0

  test "diff commands are parsed only with --diff":
    let parsed = parseKosmoCommandLine(@["--diff", "-c", "git diff HEAD~3 -- src"])
    check parsed.diff
    check parsed.diffCommand == "git diff HEAD~3 -- src"
    check parsed.paths.len == 0
    check parsed.errors.len == 0
    check parseKosmoCommandLine(@["--command", "git diff", "--diff"]).diffCommand ==
      "git diff"
    for args in [
      @["-c", "git diff"],
      @["--diff", "-c"],
      @["--diff", "-c", ""],
      @["--diff", "-c", "git diff", "-c", "git diff HEAD"],
    ]:
      check parseKosmoCommandLine(args).errors.len > 0

  test "background launch removes every background flag and keeps other arguments":
    let commandLine = parseKosmoCommandLine(
      @["--bg", "notes.md", "--literal", "--bg", "with spaces.md"]
    )
    check commandLine.background
    check not commandLine.help
    check commandLine.arguments == @["notes.md", "--literal", "with spaces.md"]
    check commandLine.filePath == "notes.md"
    check commandLine.paths == @["notes.md", "--literal", "with spaces.md"]
    check not commandLine.reusesRunningInstance()

  test "background folder launch starts a child that keeps the project path":
    let
      root = createTempDir("merenda-kosmo-bg-folder-", "")
      folder = root / "project"
    defer:
      removeDir(root)
    createDir(folder)
    let parent = parseKosmoCommandLine(@["--bg", "./project/"])
    let paths = resolveKosmoCliPaths(parent.paths, root)
    check paths.errors.len == 0
    check paths.paths == @[folder]
    check not parent.reusesRunningInstance()
    let childArguments = kosmoBackgroundChildArguments(paths.paths, parent.add)
    check childArguments == @["--new", "--", folder]
    let child = parseKosmoCommandLine(childArguments)
    check child.newInstance
    check not child.background
    check not child.reusesRunningInstance()
    check child.paths == @[folder]

  test "new instance stays attached and skips a running instance":
    let commandLine = parseKosmoCommandLine(@["./project/", "--new"])
    check commandLine.newInstance
    check not commandLine.background
    check not commandLine.reusesRunningInstance()
    check commandLine.arguments == @["./project/"]
    check commandLine.paths == @["./project/"]
    check parseKosmoCommandLine(@["./project/"]).reusesRunningInstance()
    check parseKosmoCommandLine(@["--new", "--bg"]).errors ==
      @["--bg and --new cannot be combined"]

  test "add mode is parsed without becoming a path":
    let commandLine = parseKosmoCommandLine(@["--add", "project"])
    check commandLine.add
    check commandLine.paths == @["project"]
    check commandLine.errors.len == 0
    for args in [@["--add", "--diff"], @["--add", "--file:txt"], @["--add"]]:
      check parseKosmoCommandLine(args).errors.len > 0

  test "background child arguments cannot request another background launch":
    let parent = parseKosmoCommandLine(@["project", "--bg", "README.md"])
    let child = parseKosmoCommandLine(parent.arguments)
    check parent.background
    check not child.background
    check child.arguments == @["project", "README.md"]
    check child.filePath == "project"

  test "double dash preserves a dash-prefixed path without restarting in background":
    let parent = parseKosmoCommandLine(@["--bg", "--", "--bg"])
    let child = parseKosmoCommandLine(parent.arguments)
    check parent.background
    check parent.arguments == @["--", "--bg"]
    check parent.filePath == "--bg"
    check not child.background
    check child.arguments == @["--", "--bg"]
    check child.filePath == "--bg"
    check child.paths == @["--bg"]

  test "the first non-option remains the target path":
    let commandLine = parseKosmoCommandLine(@["", "later", "--bg"])
    check commandLine.background
    check commandLine.arguments == @["", "later"]
    check commandLine.filePath == ""
    check commandLine.paths == @["", "later"]

  test "help does not become an editor path":
    let commandLine = parseKosmoCommandLine(@["--bg", "--help"])
    check commandLine.background
    check commandLine.help
    check commandLine.arguments.len == 0
    check commandLine.filePath.len == 0

  test "version does not become an editor path or background child argument":
    let commandLine = parseKosmoCommandLine(@["--bg", "--version"])
    check commandLine.background
    check commandLine.version
    check commandLine.arguments.len == 0
    check commandLine.filePath.len == 0
    let shortVersion = parseKosmoCommandLine(@["--bg", "-v"])
    check shortVersion.version
    check shortVersion.arguments.len == 0
    check shortVersion.paths.len == 0

  test "diff input is selected without becoming a path":
    let commandLine = parseKosmoCommandLine(@["--bg", "--diff"])
    check commandLine.background
    check commandLine.diff
    check commandLine.arguments.len == 0
    check commandLine.paths.len == 0

  test "double dash preserves a literal version path":
    let commandLine = parseKosmoCommandLine(@["--", "--version"])
    check not commandLine.version
    check commandLine.arguments == @["--", "--version"]
    check commandLine.filePath == "--version"
    check commandLine.paths == @["--version"]
    let shortVersionPath = parseKosmoCommandLine(@["--", "-v"])
    check not shortVersionPath.version
    check shortVersionPath.paths == @["-v"]

  test "CLI paths resolve against the invoking shell and retain input order":
    let
      root = createTempDir("merenda-kosmo-cli-paths-", "")
      folder = root / "project"
      filePath = root / "notes.md"
    defer:
      removeDir(root)
    createDir(folder)
    writeFile(filePath, "notes")
    let paths =
      resolveKosmoCliPaths(@["notes.md", "project", "new.md", "./notes.md"], root)
    check paths.errors.len == 0
    check paths.paths == @[filePath, folder, root / "new.md"]

  test "CLI path validation distinguishes new files from missing folders":
    let root = createTempDir("merenda-kosmo-cli-errors-", "")
    defer:
      removeDir(root)
    let paths =
      resolveKosmoCliPaths(@["", "missing/", "missing/child.txt", "new.txt"], root)
    check paths.paths == @[root / "new.txt"]
    check paths.errors.len == 3
    check paths.errors[0] == "Kosmo cannot open an empty path"
    check paths.errors[1].endsWith("missing")
    check paths.errors[2].endsWith("missing" / "child.txt")

  test "source positions survive resolution and detached child arguments":
    let root = createTempDir("merenda-kosmo-cli-locations-", "")
    defer:
      removeDir(root)
    writeFile(root / "source.nim", "source\n")
    for filename in ["source.nim", "new.nim"]:
      for suffix in [":2", ":2:4", "(2)", "(2,4)", "(2, 4)"]:
        let
          command = parseKosmoCommandLine(@["--bg", filename & suffix])
          resolved = resolveKosmoCliPaths(command.paths, root)
        check resolved.errors.len == 0
        check resolved.paths == @[root / (filename & suffix)]
        let child = parseKosmoCommandLine(
          kosmoBackgroundChildArguments(resolved.paths, command.add)
        )
        let childPaths = resolveKosmoCliPaths(child.paths, root)
        check childPaths.errors.len == 0
        check childPaths.paths == resolved.paths
    for suffix in [":0", "(0)", "(2, 0)", "(999999999999999999999999)"]:
      let resolved = resolveKosmoCliPaths(@["source.nim" & suffix], root)
      check resolved.paths.len == 0
      check resolved.errors.len == 1

  test "diff input is read exactly and bounded":
    let root = createTempDir("merenda-kosmo-cli-diff-", "")
    defer:
      removeDir(root)
    let path = root / "input.diff"
    writeFile(path, "@@ -1 +1 @@\n-old\n+new\n")
    let input = open(path, fmRead)
    defer:
      input.close()
    check input.readKosmoCliDiff() == "@@ -1 +1 @@\n-old\n+new\n"

    let oversizedPath = root / "oversized.diff"
    writeFile(oversizedPath, "12345")
    let oversized = open(oversizedPath, fmRead)
    defer:
      oversized.close()
    expect ValueError:
      discard oversized.readKosmoCliDiff(maxBytes = 4)
