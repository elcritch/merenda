import std/[algorithm, sets, strutils, tables]
import loadline/[sysinfo, traytext]

type
  Process* = object
    stats*: ProcSnapshot
    command*, ports*: string
    depth*: int

  Query* = object
    filter*, column*: string
    ascending*, tree*, commands*, ports*: bool

func diskRate(p: ProcSnapshot): float =
  if p.diskRead.isNone:
    -1.0
  else:
    p.diskRead.get + p.diskWrite.get(0.0)

func cell*(p: Process, column: string): string =
  let s = p.stats
  case column
  of "name":
    repeat("    ", p.depth) & s.name
  of "pid":
    $s.pid
  of "cpu":
    formatFloat(s.cpu, ffDecimal, 1) & "%"
  of "mem":
    fmtBytes(s.mem.float)
  of "disk":
    (if s.diskRead.isSome: fmtRate(s.diskRate) else: "—")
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
      cmp(x.mem, y.mem)
    of "disk":
      cmp(x.diskRate, y.diskRate)
    of "command":
      cmpIgnoreCase(a.command, b.command)
    of "ports":
      cmp(a.ports, b.ports)
    else:
      cmp(x.cpu, y.cpu)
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
