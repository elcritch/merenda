## Discover literal SSH aliases without evaluating Match conditions or
## executing any commands. OpenSSH resolves the chosen alias at connection time.
import std/[algorithm, os, sets, strutils]
import ./projects

proc fields(line: string): seq[string] =
  var word: string
  var quote: char
  var escaped = false
  for c in line:
    if escaped:
      word.add c
      escaped = false
    elif c == '\\':
      escaped = true
    elif quote != '\0':
      if c == quote:
        quote = '\0'
      else:
        word.add c
    elif c in {'"', '\''}:
      quote = c
    elif c == '#' and word.len == 0:
      break
    elif c in Whitespace or (c == '=' and result.len == 0):
      if word.len > 0:
        result.add move word
    else:
      word.add c
  if word.len > 0 and quote == '\0' and not escaped:
    result.add word

proc configuredSshHosts*(home = getHomeDir()): seq[string] =
  ## Read Host directives and local Include files only. Relative includes
  ## are relative to ~/.ssh, including in nested configuration files.
  let folder = home / ".ssh"
  var
    visited: HashSet[string]
    aliases: HashSet[string]
    hosts: seq[string]
    remaining = 1024 * 1024
  proc readConfig(path: string, depth: int) =
    if depth > 16 or visited.len >= 128 or remaining <= 0 or
        visited.containsOrIncl(path.normalizedPath()):
      return
    try:
      let info = getFileInfo(path)
      if info.kind != pcFile or info.isSpecial or info.size > remaining:
        return
      remaining -= info.size.int
      for line in lines(path):
        let parts = fields(line)
        if parts.len < 2:
          continue
        case parts[0].toLowerAscii()
        of "host":
          for i in 1 ..< parts.len:
            let host = parts[i]
            if host.validHost() and not aliases.containsOrIncl(host.toLowerAscii()):
              hosts.add host
        of "include":
          for i in 1 ..< parts.len:
            let pattern = (
              if parts[i].startsWith("~/"): home / parts[i][2 .. ^1]
              elif parts[i].isAbsolute(): parts[i]
              else: folder / parts[i]
            )
            for file in walkFiles(pattern):
              if visited.len >= 128 or remaining <= 0:
                break
              readConfig(file, depth + 1)
        else:
          discard
    except OSError, IOError:
      discard # Missing or unreadable files don't disable manual connections.

  readConfig(folder / "config", 0)
  hosts.sort(cmpIgnoreCase)
  result = move hosts
