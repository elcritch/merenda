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

  test "smoothing follows identity across reordered rows and sorts by displayed rates":
    let old = @[
      Process(stats: ProcSnapshot(pid: 1, name: "a", cpu: 100, diskRead: some(2048.0))),
      Process(stats: ProcSnapshot(pid: 2, name: "b", cpu: 10)),
    ]
    var fresh = @[
      Process(stats: ProcSnapshot(pid: 2, name: "b", cpu: 30, diskRead: some(512.0))),
      Process(stats: ProcSnapshot(pid: 1, name: "a", diskRead: some(0.0))),
    ]
    fresh.smoothRates(old, 1000)
    check fresh[1].cell("cpu") == "50.0%"
    check fresh[1].stats.cpu == 0
    check fresh[0].cell("disk") == "512 B/s"
    for column in ["cpu", "disk"]:
      check fresh.visibleRows(Query(column: column))[0].stats.pid == 1
    fresh.clearSmoothing()
    for column in ["cpu", "disk"]:
      check fresh.visibleRows(Query(column: column))[0].stats.pid == 2

  test "two half-second readings decay once and missing rates stay unknown":
    let old = @[
      Process(stats: ProcSnapshot(pid: 1, name: "a", cpu: 120, diskRead: some(100.0)))
    ]
    var middle = @[Process(stats: ProcSnapshot(pid: 1, name: "a"))]
    var last = middle
    middle.smoothRates(old, 500)
    last.smoothRates(middle, 500)
    check last[0].cell("cpu") == "60.0%"
    check last[0].cell("disk") == "—"
    var reused = @[Process(stats: ProcSnapshot(pid: 1, name: "new", cpu: 5))]
    reused.smoothRates(last, 100)
    check reused[0].cell("cpu") == "5.0%"
