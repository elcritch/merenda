## Keep OS queries off the application thread. Only one request is outstanding.
import std/[tables, sequtils, strutils, typedthreads]
import loadline/[sysinfo, cmdline, ports]
import ./processes

type
  Request* = object
    stop*, prime*, commands*, ports*: bool

  ReadingBatch* = object
    snapshot*: Snapshot
    processes*: seq[Process]

  Worker* = object
    requests: Channel[Request]
    results: Channel[ReadingBatch]
    thread: Thread[ptr Worker]

proc collect(s: var Sampler, request: Request): ReadingBatch =
  result.snapshot = s.sample(topN = high(int))
  if request.prime:
    return
  let pids = result.snapshot.procs.mapIt(it.pid)
  var commands: seq[string]
  var portsByPid: Table[int, seq[string]]
  if request.commands:
    commands = commandLines(pids)
  if request.ports:
    for port in openPorts(pids):
      portsByPid.mgetOrPut(port.pid, @[]).add port.protocol & " " & $port.port
  for i, p in result.snapshot.procs:
    var row = Process(stats: p)
    if i < commands.len:
      row.command = commands[i]
    if p.pid in portsByPid:
      row.ports = portsByPid[p.pid].join(", ")
    result.processes.add row
  result.snapshot.procs.setLen(0)

proc run(worker: ptr Worker) {.thread.} =
  var sampler: Sampler
  while true:
    let request = worker.requests.recv()
    if request.stop:
      break
    worker.results.send(sampler.collect(request))

proc start*(worker: var Worker) =
  worker.requests.open()
  worker.results.open()
  createThread(worker.thread, run, addr worker)

proc stop*(worker: var Worker) =
  worker.requests.send(Request(stop: true))
  joinThread(worker.thread)
  worker.requests.close()
  worker.results.close()

proc request*(worker: var Worker, req: Request) =
  worker.requests.send(req)

proc poll*(worker: var Worker): auto =
  worker.results.tryRecv()
