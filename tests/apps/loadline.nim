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
