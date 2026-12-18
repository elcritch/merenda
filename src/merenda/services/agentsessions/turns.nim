## Turn comparisons belong to the session worker. Never diff an old chat
## against the current checkout or use its transcript to choose a Git root.
import std/[monotimes, options, strutils, tables, times]
import ../git/workingdiff
import ./[types, livechat]

type
  DiffKey = tuple[chat: AgentKey, turn: string]
  PromptAnchor = object
    text, started, finished: string

  TurnTracker* = object
    before: WorkingSnapshot
    project: string
    provider: AgentProvider
    local, preview: bool
    observed: DiffKey
    nextCheck: MonoTime
    saved: OrderedTable[DiffKey, TurnDiff]
    acpAnchors: Table[DiffKey, PromptAnchor]
    current: PromptAnchor
    savedBytes: int

proc remember(tracker: var TurnTracker, key: DiffKey, diff: TurnDiff) =
  if key.chat.id.len == 0 or key.turn.len == 0:
    return
  if key in tracker.saved:
    tracker.savedBytes -= tracker.saved[key].patch.len
    tracker.saved.del(key)
    tracker.acpAnchors.del(key)
  if diff.patch.len > 0:
    tracker.saved[key] = diff
    tracker.savedBytes += diff.patch.len
  while tracker.savedBytes > 32 * 1024 * 1024:
    var oldest: DiffKey
    for key in tracker.saved.keys:
      oldest = key
      break
    tracker.savedBytes -= tracker.saved[oldest].patch.len
    tracker.saved.del(oldest)
    tracker.acpAnchors.del(oldest)

proc beginTurn*(tracker: var TurnTracker, request: ChatRequest) =
  tracker.observed = (AgentKey.default, "")
  tracker.project = request.project
  tracker.provider = request.provider
  tracker.current = PromptAnchor(
    text: request.prompt, started: now().utc().format("yyyy-MM-dd'T'HH:mm:ss")
  )
  tracker.local = true
  tracker.preview = false
  tracker.before = workingSnapshot(request.project)
  tracker.nextCheck = getMonoTime()

proc progress*(tracker: var TurnTracker, update: var ChatUpdate) =
  if not tracker.local:
    return # A steer/interrupt sent to a different client owns no local turn.
  if update.done or (update.toolFinished and getMonoTime() >= tracker.nextCheck):
    let patch = tracker.before.workingDiff()
    # A subsequent command may have reverted the entire workspace preview.
    # Restore the provider's latest diff (possibly empty) in that case.
    if tracker.preview:
      update.diffChanged = true
    tracker.preview = patch.len > 0
    if patch.len > 0:
      update.diff = turnDiff(tracker.project, patch, workspace = true)
      update.diffChanged = true
    tracker.nextCheck = getMonoTime() + initDuration(seconds = 2)
  if update.done:
    tracker.before = WorkingSnapshot()
    tracker.local = false
    let key: DiffKey = ((tracker.provider, update.sessionId), update.turnId)
    tracker.remember(key, update.diff)
    if key in tracker.saved and key.turn.startsWith("acp-"):
      tracker.current.finished = now().utc().format("yyyy-MM-dd'T'HH:mm:ss")
      tracker.acpAnchors[key] = move tracker.current
    tracker.current = PromptAnchor()

proc reconcileAcpDiffs(tracker: var TurnTracker, session: AgentSession) =
  ## ACP prompt completions lack native turn IDs. Re-key unambiguous matches
  ## once the local transcript reports their persisted prompt and timestamp.
  var matches: seq[tuple[source, target: DiffKey]]
  for key, anchor in tracker.acpAnchors:
    if key.chat != session.key:
      continue
    var match: string
    for prompt in session.prompts:
      if prompt.turnId.len == 0 or prompt.timestamp.len < 19 or
          prompt.text != anchor.text:
        continue
      let written = prompt.timestamp[0 .. 18]
      if written < anchor.started or written > anchor.finished:
        continue
      if match.len > 0 and match != prompt.turnId:
        match = ""
        break
      match = prompt.turnId
    if match.len > 0:
      matches.add (key, (key.chat, match))
  for (source, target) in matches:
    # Moving a key can evict other old snapshots when the byte cap is tight.
    if source in tracker.saved:
      let diff = tracker.saved[source]
      tracker.remember(source, TurnDiff())
      tracker.remember(target, diff)

proc observe*(
    tracker: var TurnTracker,
    project: string,
    session: var AgentSession,
    workingClaude: string,
) =
  ## Compare only a continuous observation of the selected external turn.
  tracker.reconcileAcpDiffs(session)
  var active = session.activeTurn.get("")
  if session.provider == apClaude and workingClaude.len > 0 and
      session.id == workingClaude and session.prompts.len > 0:
    active = session.prompts[^1].turnId
  let current: DiffKey = (session.key, active)
  if not tracker.local and current != tracker.observed:
    let last = tracker.observed
    if last.chat == session.key and last.turn.len > 0 and active.len == 0 and
        session.prompts.len > 0 and session.prompts[^1].turnId == last.turn:
      let patch = tracker.before.workingDiff()
      if patch.len > 0:
        tracker.remember(last, turnDiff(project, patch, workspace = true))
    tracker.observed = current
    tracker.before = (
      if active.len > 0 and current notin tracker.saved:
        workingSnapshot(project)
      else: WorkingSnapshot()
    )
  for key, diff in tracker.saved:
    if key.chat == session.key:
      session.turnDiffs[key.turn] = diff
