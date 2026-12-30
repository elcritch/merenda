import std/[monotimes, times, unittest]
import merenda/nimkit
import merenda/nimkit/transitions

suite "NimKit drawing transitions":
  test "interruptions preserve the displayed value and identical samples keep the deadline":
    let start = getMonoTime()
    var value: FloatTransition
    value.retarget(80, 500.ms, easeOutTiming(), start)
    let middle = start + 250.ms
    check value.valueAt(middle) == 60
    value.retarget(20, 500.ms, linearTiming(), middle)
    check value.valueAt(middle) == 60
    value.retarget(20, 500.ms, linearTiming(), middle + 250.ms)
    check value.valueAt(middle + 250.ms) == 40
    check value.valueAt(middle + 500.ms) == 20
    value.retarget(90, 0.ms, now = middle + 600.ms)
    check value.valueAt(middle + 600.ms) == 90
