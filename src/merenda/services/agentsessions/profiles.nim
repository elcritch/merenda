## Configuration folders that select a coding client's account.
##
## Codex reads `CODEX_HOME` and Claude Code reads `CLAUDE_CONFIG_DIR`. People
## who keep a work and a personal account usually point them at folders such
## as `~/.codex` and `~/.codex-personal`.
import std/[algorithm, os, strutils]
import ./types
from ./claudecode import claudeConfigDirectory
from ./codex import codexHome

type AgentProfile* = object
  provider*: AgentProvider
  name*: string ## "Default" for `~/.codex`, or `personal` for `~/.codex-personal`.
  directory*: string

const
  CodexMarkers = ["config.toml", "auth.json", "sessions"]
  ClaudeMarkers = ["settings.json", ".credentials.json", "projects"]

func folderPrefix(provider: AgentProvider): string =
  case provider
  of apClaude: ".claude"
  of apCodex: ".codex"

proc defaultDirectory*(provider: AgentProvider): string =
  ## The folder the client uses without an override, honoring the environment.
  case provider
  of apClaude:
    claudeConfigDirectory()
  of apCodex:
    codexHome()

proc sameDirectory(a, b: string): bool =
  normalizedPath(absolutePath(a)) == normalizedPath(absolutePath(b))

proc profileName*(
    provider: AgentProvider, directory: string, home = getHomeDir()
): string =
  ## Name a configuration folder after its suffix, such as `personal`.
  let
    prefix = provider.folderPrefix()
    folder = directory.normalizedPath().extractFilename()
  result = (
    if sameDirectory(directory, home / prefix): "Default"
    elif folder.startsWith(prefix & "-") and folder.len > prefix.len + 1:
      folder[prefix.len + 1 .. ^1]
    else: folder
  )

proc agentProfiles*(
    provider: AgentProvider, home = getHomeDir(), current = defaultDirectory(provider)
): seq[AgentProfile] =
  ## The client's folders in the home directory: `~/.codex` first, then each
  ## `~/.codex-NAME` that holds a configuration, sorted by name. `current`
  ## is listed even when it lives elsewhere.
  let
    prefix = provider.folderPrefix()
    markers = (if provider == apCodex: @CodexMarkers
    else: @ClaudeMarkers)
  var others: seq[AgentProfile]
  for kind, path in walkDir(home):
    if kind notin {pcDir, pcLinkToDir}:
      continue
    let folder = path.extractFilename()
    if folder != prefix and
        not (folder.startsWith(prefix & "-") and folder.len > prefix.len + 1):
      continue
    var configured = false
    for marker in markers:
      if fileExists(path / marker) or dirExists(path / marker):
        configured = true
        break
    if not configured and not sameDirectory(path, current):
      continue
    let profile = AgentProfile(
      provider: provider, name: provider.profileName(path, home), directory: path
    )
    if folder == prefix:
      result.add profile
    else:
      others.add profile
  others.sort(
    proc(a, b: AgentProfile): int =
      cmp(a.name.toLowerAscii(), b.name.toLowerAscii())
  )
  result.add others
  var listed = false
  for profile in result:
    if sameDirectory(profile.directory, current):
      listed = true
      break
  if not listed and current.len > 0:
    result.insert(
      AgentProfile(
        provider: provider,
        name: provider.profileName(current, home),
        directory: current,
      ),
      0,
    )
