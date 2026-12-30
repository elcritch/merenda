import std/unittest
import loadline/sysinfo
import ../../apps/loadline/monitor/processes

suite "Loadline process table":
  let rows = @[
    Process(stats: ProcSnapshot(pid: 8, name: "parent", diskRead: some(0.0))),
    Process(stats: ProcSnapshot(pid: 123, ppid: 8, name: "Worker"), ports: "TCP 8080"),
    Process(stats: ProcSnapshot(pid: 23, name: "other"), command: "run Worker"),
  ]
  test "app.js procRows keeps ancestors and only searches enabled columns":
    let tree = rows.visibleRows(Query(tree: true, filter: "worker"))
    check tree.len == 2
    check tree[0].stats.pid == 8
    check tree[1].depth == 1
    check rows.visibleRows(Query(filter: "worker", commands: true)).len == 2
    check rows.visibleRows(Query(filter: "8080")).len == 0
    check rows.visibleRows(Query(filter: "8080", ports: true))[0].stats.pid == 123
    check rows.visibleRows(Query(filter: "23")).len == 1
  test "app.js compareProcs ranks idle disks above unknown and breaks ties by PID":
    let sorted = rows.visibleRows(Query(column: "disk"))
    check sorted[0].stats.pid == 8
    check sorted[1].stats.pid == 123
    check sorted[2].stats.pid == 23

  test "smoothing follows identity across reordered rows and sorts by displayed values":
    let old = @[
      Process(
        stats:
          ProcSnapshot(pid: 1, name: "a", cpu: 100, mem: 3072, diskRead: some(2048.0))
      ),
      Process(stats: ProcSnapshot(pid: 2, name: "b", cpu: 10)),
    ]
    var fresh = @[
      Process(
        stats:
          ProcSnapshot(pid: 2, name: "b", cpu: 30, mem: 1536, diskRead: some(512.0))
      ),
      Process(stats: ProcSnapshot(pid: 1, name: "a", mem: 1024, diskRead: some(0.0))),
    ]
    fresh.smoothMetrics(old, 2000)
    check fresh[1].cell("cpu") == "50.0%"
    check fresh[1].stats.cpu == 0
    check fresh[1].cell("mem") == "2.0 KB"
    check fresh[1].stats.mem == 1024
    check fresh[0].cell("disk") == "512 B/s"
    for column in ["cpu", "mem", "disk"]:
      check fresh.visibleRows(Query(column: column))[0].stats.pid == 1
    fresh.clearSmoothing()
    check fresh[1].cell("mem") == "1.0 KB"
    for column in ["cpu", "mem", "disk"]:
      check fresh.visibleRows(Query(column: column))[0].stats.pid == 2

  test "two one-second readings halve the prior value and missing rates stay unknown":
    let old = @[
      Process(stats: ProcSnapshot(pid: 1, name: "a", cpu: 120, diskRead: some(100.0)))
    ]
    var middle = @[Process(stats: ProcSnapshot(pid: 1, name: "a"))]
    var last = middle
    middle.smoothMetrics(old, 1000)
    last.smoothMetrics(middle, 1000)
    check last[0].cell("cpu") == "60.0%"
    check last[0].cell("disk") == "—"
    var reused = @[Process(stats: ProcSnapshot(pid: 1, name: "new", cpu: 5))]
    reused.smoothMetrics(last, 100)
    check reused[0].cell("cpu") == "5.0%"
