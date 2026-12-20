## Synchronous session operations owned by the viewer's background actor.
import std/[algorithm, os, tables]
import ./[claudecode, codex, commands, hooks]
export claudecode, codex, commands, hooks

type
  SessionQuery* = object
    project*, claudeDirectory*, codexDirectory*: string
    workingClaude*: string
    liveChats*: seq[AgentKey] ## Chats whose turns run in this app's runners.
    filter*: AgentFilter
    selected*: AgentSessionSummary
    limit*: int

  SessionStore* = object
    index: CodexIndex
    reader: CodexReader
    claudeTitles: Table[string, AgentSessionSummary]

proc stamps*(store: var SessionStore, query: SessionQuery): seq[AgentFileStamp] =
  # The sidebar still tracks arrivals while the reader is pinned to one chat.
  if query.filter.includes(apClaude):
    result = claudeTranscriptStamps(query.project, "", query.claudeDirectory)
  if query.filter.includes(apCodex):
    result.add store.index.codexStamps(query.codexDirectory, query.project)

proc summaries*(
    store: var SessionStore, query: SessionQuery
): seq[AgentSessionSummary] =
  let limit = max(query.limit, AgentSessionListLimit)
  if query.filter.includes(apClaude):
    try:
      result = listClaudeSessions(
        query.project, query.claudeDirectory, limit, readTitles = false
      )
    except OSError:
      discard
  if query.filter.includes(apCodex):
    result.add store.index.listCodexSessions(limit)
  result.sort(
    proc(a, b: AgentSessionSummary): int =
      cmp(b.modified, a.modified)
  )
  if result.len > limit:
    result.setLen(limit)
  for summary in result.mitems:
    if summary.provider == apClaude:
      let cached = store.claudeTitles.getOrDefault(summary.path)
      if cached.modified == summary.modified and cached.size == summary.size:
        summary.title = cached.title
        summary.working = cached.working
      else:
        (summary.title, summary.working) = scanClaudeSummary(summary.path)
        store.claudeTitles[summary.path] = summary

proc readSession*(store: var SessionStore, summary: AgentSessionSummary): AgentSession =
  case summary.provider
  of apClaude:
    # Drop the previous chat's cached command payloads when switching providers.
    store.reader = CodexReader()
    readClaudeSession(summary.path)
  of apCodex:
    store.reader.readCodexSession(summary.path)

func matches*(query: SessionQuery, event: AgentHookEvent): bool =
  if not query.filter.includes(event.provider):
    return
  case event.provider
  of apClaude:
    if event.transcriptPath.len > 0:
      return
        event.transcriptPath.parentDir() ==
        claudeProjectDirectory(query.project, query.claudeDirectory)
    event.cwd.len > 0 and
      claudeProjectSlug(event.cwd) == claudeProjectSlug(query.project)
  of apCodex:
    event.cwd.len > 0 and normalizedPath(event.cwd) == query.project
