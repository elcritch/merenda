import std/[algorithm, math, sets, strutils, tables]
import loadline/[sysinfo, traytext]

type
  Metrics = object
    cpu, memory, disk: float

  Process* = object
    stats*: ProcSnapshot
    command*, ports*: string
    depth*: int
    average: Option[Metrics]
    sortKey: Metrics

  Query* = object
    filter*, column*: string
    ascending*, tree*, commands*, ports*: bool

func diskRate(p: ProcSnapshot): float =
  if p.diskRead.isNone:
    -1.0
  else:
    p.diskRead.get + p.diskWrite.get(0.0)

func metrics(p: Process): Metrics =
  if p.average.isSome:
    return p.average.get
  Metrics(cpu: p.stats.cpu, memory: p.stats.mem.float, disk: p.stats.diskRate)

func sortMetrics(p: Process): Metrics =
  if p.average.isSome: p.sortKey else: p.metrics

func stableKey(previous, current, minimum, fraction: float): float =
  ## Hold each key independently so comparisons remain transitive. Compare
  ## against the last accepted key so small changes can accumulate.
  if previous < 0 or current < 0 or
      abs(current - previous) >= max(minimum, abs(previous) * fraction):
    return current
  previous

proc clearSmoothing*(rows: var seq[Process]) =
  for row in rows.mitems:
    row.average = none(Metrics)

proc smoothMetrics*(rows: var seq[Process], previous: seq[Process], elapsedMs: float) =
  ## Four-second half-life regardless of sampling interval. Match only the
  ## adjacent batch so exited processes leave no history behind.
  if elapsedMs <= 0 or previous.len == 0:
    return
  const halfLifeMs = 4000.0
  let weight = pow(0.5, elapsedMs / halfLifeMs)
  var byPid = initTable[int, int](previous.len)
  for i, row in previous:
    byPid[row.stats.pid] = i
  for row in rows.mitems:
    let i = byPid.getOrDefault(row.stats.pid, -1)
    if i < 0 or previous[i].stats.name != row.stats.name:
      continue
    let old = previous[i].metrics
    var value = row.metrics
    value.cpu += weight * (old.cpu - value.cpu)
    value.memory += weight * (old.memory - value.memory)
    if value.disk >= 0 and old.disk >= 0:
      value.disk += weight * (old.disk - value.disk)
    row.average = some(value)
    let key = previous[i].sortMetrics
    row.sortKey = Metrics(
      cpu: stableKey(key.cpu, value.cpu, 1, 0.08),
      memory: stableKey(key.memory, value.memory, 1024 * 1024, 0.02),
      disk: stableKey(key.disk, value.disk, 4096, 0.10),
    )

func cell*(p: Process, column: string): string =
  let s = p.stats
  case column
  of "name":
    repeat("    ", p.depth) & s.name
  of "pid":
    $s.pid
  of "cpu":
    formatFloat(p.metrics.cpu, ffDecimal, 1) & "%"
  of "mem":
    fmtBytes(p.metrics.memory)
  of "disk":
    (if s.diskRead.isSome: fmtRate(p.metrics.disk) else: "—")
  of "ports":
    p.ports
  of "command":
    p.command
  else:
    ""

func compare(a, b: Process, q: Query): int =
  let x = a.stats
  let y = b.stats
  result =
    case q.column
    of "name":
      cmpIgnoreCase(x.name, y.name)
    of "pid":
      cmp(x.pid, y.pid)
    of "mem":
      cmp(a.sortMetrics.memory, b.sortMetrics.memory)
    of "disk":
      cmp(a.sortMetrics.disk, b.sortMetrics.disk)
    of "command":
      cmpIgnoreCase(a.command, b.command)
    of "ports":
      cmp(a.ports, b.ports)
    else:
      cmp(a.sortMetrics.cpu, b.sortMetrics.cpu)
  if result == 0:
    result = cmp(x.pid, y.pid)
  if not q.ascending:
    result = -result

func visibleRows*(processes: seq[Process], q: Query): seq[Process] =
  let filter = q.filter.strip.toLowerAscii
  var
    parents: Table[int, int]
    children: Table[int, seq[Process]]
    roots: seq[Process]
    keep: HashSet[int]
  if q.tree:
    for p in processes:
      parents[p.stats.pid] = p.stats.ppid
  for p in processes:
    let s = p.stats
    let matches =
      filter.len == 0 or filter in s.name.toLowerAscii or ($s.pid).startsWith(filter) or
      (q.commands and filter in p.command.toLowerAscii) or
      (q.ports and filter in p.ports.toLowerAscii)
    if not q.tree:
      if matches:
        roots.add p
    else:
      if s.ppid != s.pid and s.ppid in parents:
        children.mgetOrPut(s.ppid, @[]).add p
      else:
        roots.add p
      if matches:
        var pid = s.pid
        while pid in parents and not keep.containsOrIncl(pid):
          pid = parents[pid]

  proc walk(nodes: var seq[Process], depth: int, rows: var seq[Process]) =
    nodes.sort(
      proc(a, b: Process): int =
        compare(a, b, q)
    )
    for p in nodes:
      let pid = p.stats.pid
      if q.tree and pid notin keep:
        continue
      rows.add p
      rows[^1].depth = depth
      if pid in children:
        walk(children[pid], depth + 1, rows)

  walk(roots, 0, result)
