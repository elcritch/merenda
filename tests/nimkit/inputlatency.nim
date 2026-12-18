import std/[json, os, tempfiles, unittest]

import ../benchmarks/input_latency_summary

proc event(
    stage: string, ms: int, identity = 0'u64, detail = 0'u64, thread = 1'u64
): JsonNode =
  %*{
    "stage": stage,
    "ticks": ms.int64 * 1_000_000,
    "thread": thread,
    "identity": identity,
    "detail": detail,
  }

proc analyzeTrace(events: openArray[JsonNode]): JsonNode =
  let (file, path) = createTempFile("input-latency-", ".jsonl")
  defer:
    discard tryRemoveFile(path)
  try:
    for event in events:
      file.writeLine $event
  finally:
    file.close()
  analyze(path)

suite "NimKit input latency summary":
  test "hover dispatches account for scale and round ties to even":
    let report = analyzeTrace(
      [
        event("render-host-attached", 0, 42, 8),
        event("workload-start", 0, 42, 1000),
        event("input-post", 1, 0),
        event("input-move-start", 2, 42, 2000),
        event("input-move-end", 3, 42),
        event("input-post", 4, 2),
        event("input-move-start", 5, 42, 2050),
        event("input-move-end", 6, 42),
        event("workload-end", 7),
      ]
    )
    check report["posted"].getInt == 2
    check report["dispatched"].getInt == 2
    check report["post -> dispatch"]["p50"].getFloat == 1.0
    check report["input -> display"].kind == JNull
    check "each scroll -> first display" notin report

  test "a coalesced scroll frame keeps both inputs and its own drawable":
    let report = analyzeTrace(
      [
        event("render-host-attached", 0, 42, 8),
        event("render-host-attached", 0, 43, uint64.high),
        event("workload-start", 0, 42, 1000),
        event("companion-window", 0, 43),
        event("input-post", 1, 0),
        event("input-scroll-delivery-start", 2, 0),
        event("input-scroll-start", 2, 42),
        event("input-scroll-end", 3, 42),
        event("input-scroll-delivery-end", 3),
        event("input-post", 4, 1),
        event("input-scroll-delivery-start", 5, 1),
        event("input-scroll-start", 5, 42),
        event("input-scroll-end", 6, 42),
        event("input-scroll-delivery-end", 6),
        event("submit-start", 7, 8, 1),
        event("render-start", 8, 8, 1, 2),
        event("drawable-start", 9, 99, 1, 2),
        event("submit-start", 10, uint64.high, 1),
        event("render-start", 11, uint64.high, 1, 3),
        event("drawable-start", 12, 100, 1, 3),
        event("drawable-ready", 13, 100, 1, 3),
        event("present", 14, uint64.high, 1, 3),
        event("drawable-ready", 46, 99, 1, 2),
        event("present", 50, 8, 1, 2),
        event("workload-end", 70),
        # Display callbacks are written after the renderer trace.
        event("drawable-displayed", 20, 100, 1, 4),
        event("drawable-displayed", 65, 99, 1, 4),
      ]
    )
    check report["companion displayed"].getInt == 1
    check report["input -> display"]["p50"].getFloat == 61.0
    check report["each scroll -> first display"]["count"].getInt == 2
    check report["each scroll -> first display"]["max"].getFloat == 64.0
    check report["scrolls without a subsequent display"].getInt == 0
    let stall = report["renderer stalls over 30 ms"]["longest"][0]
    check stall["window"].getStr == "target"
    check stall["drawable_wait_ms"].getFloat == 37.0
