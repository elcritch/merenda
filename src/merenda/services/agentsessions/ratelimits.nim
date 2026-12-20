## Remaining five-hour and weekly capacity of Codex and Claude Code accounts.
##
## Codex reports whole snapshots in its rollout files and through its
## app-server. Claude Code reports one window at a time in `rate_limit_event`
## messages. Both become an `AgentRateLimits` value that `merge` keeps current.
import std/[algorithm, json, os, strutils, times]
from ./codex import codexHome
from ./types import AgentFileStamp, fileStamp

type
  AgentRateWindow* = object
    ## One rolling usage window, such as the five-hour or the weekly limit.
    known*: bool ## Whether `usedPercent` was reported.
    usedPercent*: float32 ## Share of the window already used, 0..100.
    windowMinutes*: int ## Window length as reported, such as 300 or 10080.
    resetsAt*: int64 ## Unix seconds when the window resets; 0 when unknown.

  AgentRateLimits* = object ## The five-hour and weekly windows of one account.
    fiveHour*, weekly*: AgentRateWindow
    observedAt*: int64 ## Unix seconds when the newest window was reported.
    planType*: string ## Codex plan, such as `plus` or `pro`, when reported.

  RateSlot = enum
    rsNone
    rsFiveHour
    rsWeekly

const
  FiveHourMinutes = 5 * 60
  WeeklyMinutes = 7 * 24 * 60
  CodexLimitId = "codex"
  CodexTailBytes = 256 * 1024
  CodexDayFolders = 7 ## Newest date folders searched for active rollouts.
  CodexFileLimit = 8 ## Most recently modified rollouts read per call.

func expired*(window: AgentRateWindow, now: int64): bool =
  ## Whether the window has reset, restoring its full capacity.
  window.resetsAt > 0 and window.resetsAt <= now

func isKnown*(window: AgentRateWindow, now: int64): bool =
  ## Whether `remainingPercent` is a reported or reset value rather than a guess.
  window.known or window.expired(now)

func remainingPercent*(window: AgentRateWindow, now: int64): float32 =
  ## Capacity left in 0..100. A window whose reset time has passed is fully
  ## available. Unknown windows also report 100; check `isKnown` before
  ## showing one.
  result = 100
  if window.known and not window.expired(now):
    result = clamp(100'f32 - window.usedPercent, 0'f32, 100'f32)

func present(window: AgentRateWindow): bool =
  window.known or window.resetsAt > 0

func isEmpty*(limits: AgentRateLimits): bool =
  ## Whether no source has reported either window.
  not limits.fiveHour.present and not limits.weekly.present

func mergeWindow(current: var AgentRateWindow, newer: AgentRateWindow, isNewer: bool) =
  if not newer.present:
    return
  if not isNewer:
    if not current.present:
      current = newer
  elif newer.known:
    current = newer
  elif newer.resetsAt > current.resetsAt and (not current.known or current.resetsAt > 0):
    # A later reset starts a new period, so the older percentage no longer applies.
    current = newer

func merge*(limits: var AgentRateLimits, newer: AgentRateLimits): bool {.discardable.} =
  ## Apply a newer, possibly partial snapshot window by window. Reported
  ## windows replace older ones and windows `newer` lacks keep their values.
  ## A snapshot observed before `limits` only fills windows `limits` lacks.
  ## Returns whether a window or the plan changed.
  let
    before = limits
    isNewer = newer.observedAt >= limits.observedAt
  limits.fiveHour.mergeWindow(newer.fiveHour, isNewer)
  limits.weekly.mergeWindow(newer.weekly, isNewer)
  if newer.planType.len > 0 and (isNewer or limits.planType.len == 0):
    limits.planType = newer.planType
  if isNewer and not newer.isEmpty:
    limits.observedAt = newer.observedAt
  result =
    limits.fiveHour != before.fiveHour or limits.weekly != before.weekly or
    limits.planType != before.planType

func field(node: JsonNode, snake, camel: string): JsonNode =
  result = node{snake}
  if result.isNil:
    result = node{camel}

func isNumber(node: JsonNode): bool =
  not node.isNil and node.kind in {JInt, JFloat}

func integer(node: JsonNode): int64 =
  if node.isNil:
    return
  case node.kind
  of JInt:
    result = node.getBiggestInt()
  of JFloat:
    let value = node.getFloat()
    # NaN fails both comparisons.
    if value > -1e15 and value < 1e15:
      result = int64(value)
  else:
    discard

func seconds(node: JsonNode): int64 =
  ## Unix seconds, accepting milliseconds; 0 when missing or negative.
  result = max(node.integer(), 0)
  if result > 100_000_000_000'i64:
    result = result div 1000

func percent(value: float): float32 =
  (if value >= 0: float32(min(value, 100.0)) else: 0'f32)

func slot(minutes: int64): RateSlot =
  ## Classify by length: Codex puts the weekly window in `primary` when a plan
  ## has no five-hour limit, and older rollouts report 299 and 10079 minutes.
  if minutes in 4 * 60'i64 .. 6 * 60'i64:
    rsFiveHour
  elif minutes in 6 * 24 * 60'i64 .. 8 * 24 * 60'i64:
    rsWeekly
  else:
    rsNone

func codexWindow(node: JsonNode): (RateSlot, AgentRateWindow) =
  if node.isNil or node.kind != JObject:
    return
  let used = node.field("used_percent", "usedPercent")
  if not used.isNumber:
    return
  let minutes = node.field("window_minutes", "windowDurationMins").integer()
  result[0] = minutes.slot()
  if result[0] != rsNone:
    result[1] = AgentRateWindow(
      known: true,
      usedPercent: percent(used.getFloat()),
      windowMinutes: int(minutes),
      resetsAt: node.field("resets_at", "resetsAt").seconds(),
    )

func codexRateLimits*(node: JsonNode, observedAt: int64): AgentRateLimits =
  ## Read a Codex `RateLimitSnapshot` in the rollout's snake_case or the
  ## app-server's camelCase. `node` may also wrap the snapshot in
  ## `rate_limits` or `rateLimits`, as a `token_count` payload, an
  ## `account/rateLimits/read` response or `account/rateLimits/updated`
  ## params do. Windows other than five hours and a week, and buckets other
  ## than `codex`, are ignored.
  var snapshot = node
  let wrapped = node.field("rate_limits", "rateLimits")
  if not wrapped.isNil:
    snapshot = wrapped
  if snapshot.isNil or snapshot.kind != JObject:
    return
  let limitId = snapshot.field("limit_id", "limitId").getStr()
  if limitId.len > 0 and limitId != CodexLimitId:
    return
  for key in ["primary", "secondary"]:
    let (slot, window) = snapshot{key}.codexWindow()
    case slot
    of rsFiveHour:
      result.fiveHour = window
    of rsWeekly:
      result.weekly = window
    of rsNone:
      discard
  result.planType = snapshot.field("plan_type", "planType").getStr()
  result.observedAt = observedAt

proc applyClaudeRateLimitEvent*(
    limits: var AgentRateLimits, event: JsonNode, observedAt: int64
): bool =
  ## Apply a Claude Code stream-json `rate_limit_event`, or its
  ## `rate_limit_info`. Only the five-hour and seven-day windows are tracked;
  ## model-specific and overage limits are ignored. A rejection without a
  ## utilization counts as fully used. Returns whether a window changed.
  var info = event{"rate_limit_info"}
  if info.isNil:
    info = event
  if info.isNil or info.kind != JObject:
    return
  var window: AgentRateWindow
  case info.field("rate_limit_type", "rateLimitType").getStr()
  of "five_hour":
    window.windowMinutes = FiveHourMinutes
  of "seven_day":
    window.windowMinutes = WeeklyMinutes
  else:
    return
  window.resetsAt = info.field("resets_at", "resetsAt").seconds()
  let utilization = info{"utilization"}
  if utilization.isNumber:
    window.known = true
    window.usedPercent = percent(utilization.getFloat() * 100)
  elif info{"status"}.getStr() == "rejected":
    window.known = true
    window.usedPercent = 100
  var update = AgentRateLimits(observedAt: observedAt)
  if window.windowMinutes == FiveHourMinutes:
    update.fiveHour = window
  else:
    update.weekly = window
  result = limits.merge(update)

proc unixSeconds(timestamp: string): int64 =
  if timestamp.len < 19:
    return
  try:
    result = parse(timestamp[0 .. 18], "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime().toUnix()
  except CatchableError:
    discard

proc numberedDirs(dir: string): seq[string] =
  ## Date folders such as `2026` or `07`, newest first.
  for kind, path in walkDir(dir):
    let name = path.lastPathPart()
    if kind in {pcDir, pcLinkToDir} and name.len > 0 and name.allCharsInSet(Digits):
      result.add path
  result.sort(Descending)

proc recentRollouts(root: string): seq[AgentFileStamp] =
  ## Rollouts in the newest date folders, most recently modified first. A
  ## long session keeps writing to the folder of the day it started.
  var days = 0
  block walk:
    for year in root.numberedDirs():
      for month in year.numberedDirs():
        for day in month.numberedDirs():
          for kind, path in walkDir(day):
            if kind in {pcFile, pcLinkToFile} and path.endsWith(".jsonl"):
              let stamp = fileStamp(path)
              if stamp.size > 0:
                result.add stamp
          inc days
          if days >= CodexDayFolders:
            break walk
  result.sort(
    proc(a, b: AgentFileStamp): int =
      cmp(b.modified, a.modified)
  )

proc tokenCountLimits(line: string, fallback: int64): AgentRateLimits =
  try:
    let record = parseJson(line)
    let payload = record{"payload"}
    if record{"type"}.getStr() == "event_msg" and
        payload{"type"}.getStr() == "token_count":
      let observed = record{"timestamp"}.getStr().unixSeconds()
      result = payload.codexRateLimits(if observed > 0: observed else: fallback)
  except CatchableError:
    discard

proc lastSnapshot(stamp: AgentFileStamp): AgentRateLimits =
  ## The last rate limits in a rollout's tail. Earlier records are skipped
  ## to bound the cost of multi-megabyte rollouts.
  let
    start = max(stamp.size - CodexTailBytes - 1, 0)
    file = open(stamp.path)
  var text: string
  try:
    file.setFilePos(start)
    text = newString(int(stamp.size - start))
    if text.len > 0:
      text.setLen(file.readBuffer(text[0].addr, text.len))
  finally:
    file.close()
  var first = 0
  if start > 0:
    # The tail begins inside a record unless the byte before it ends one.
    first = text.find('\n') + 1
    if first == 0:
      return
  let fallback = stamp.modified.toUnix()
  var stop = text.len
  while stop > first:
    let
      newline = text.rfind('\n', start = first, last = stop - 1)
      lineStart = (if newline < 0: first else: newline + 1)
    if lineStart < stop and text.find("\"token_count\"", lineStart, stop - 1) >= 0:
      result = text[lineStart ..< stop].tokenCountLimits(fallback)
      if not result.isEmpty:
        return
    stop = newline
  result = AgentRateLimits()

proc readCodexRateLimits*(home = codexHome()): AgentRateLimits =
  ## The newest rate limits Codex recorded in its rollouts under `home`, or
  ## an empty value when none are found. Reads at most the last 256 KiB of a
  ## few recently modified rollouts from the newest date folders, so the cost
  ## stays small however long the session history grows. Records without
  ## rate limits and incomplete or corrupt lines are skipped.
  var opened = 0
  try:
    for stamp in recentRollouts(home / "sessions"):
      if opened >= CodexFileLimit or
          (result.observedAt > 0 and stamp.modified.toUnix() < result.observedAt):
        break
      inc opened
      try:
        let snapshot = stamp.lastSnapshot()
        if not snapshot.isEmpty and snapshot.observedAt > result.observedAt:
          result = snapshot
      except CatchableError:
        discard
  except CatchableError:
    discard
