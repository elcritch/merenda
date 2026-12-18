# Input latency diagnostics

`tests/benchmark_input_latency_native.nim` measures how quickly Kosmo displays
a frame after hover or scroll input on macOS. Build and run it from the
repository root.

```sh
nim c -d:release --debuginfo:on --linedir:on -d:nimkitTerminalTrace tests/benchmark_input_latency_native.nim
tests/benchmark_input_latency_native hover readme /tmp/kosmo-hover.jsonl
tests/benchmark_input_latency_native scroll readme /tmp/kosmo-scroll.jsonl
tests/benchmark_input_latency_native cover-scroll readme /tmp/kosmo-cover.jsonl
nim c -r tests/benchmarks/input_latency_summary.nim /tmp/kosmo-{hover,scroll,cover}.jsonl
```

The probe opens a Kosmo window on the current directory and briefly brings it
to the front. After two seconds, a user-interactive injector thread sleeps
between deadlines and posts 600 events at 125 Hz into the application's AppKit
queue. The summary includes post gaps so scheduler delays in the injector are
visible during load tests. For scroll input, an AppKit event monitor
turns each queued marker into a scroll event and delivers it to the native
view. Siwin and NimKit then handle it as scroll input. The system pointer stays
in place.

| Workload | Input |
| --- | --- |
| `hover` | Sweeps the pointer up and down the file tree. |
| `scroll` | Scrolls the open document 24 pixels per event. |
| `switch` | Hovers while deactivating and reactivating Kosmo every 1.2 s. |
| `switch-scroll` | Scrolls while deactivating and reactivating Kosmo. |
| `cover-scroll` | Covers the scrolling window for 280 ms and 1,320 ms while a second window animates a progress bar. |
| `resize` | Hovers while resizing the window every 400 ms. |

In `resize` traces, `native-resize-start` and `native-resize-end` bracket each
AppKit size change. Match `submit-start` inside that interval to its
`resize-frame-completed` or `resize-frame-expired` event by host and render ID.
Completion means Siwin accepted the drawable for the resize transaction. Metal's
`drawable-displayed` timestamp measures when it reached the screen.

The second argument opens `none`, a `source` file, `readme`, the agent `chat`
sessions, or `occluded`, which opens the README and runs a busy terminal in a
second window behind it. Pass `2` or `3` after the output path to set the
drawable count for that run. Omit it to use the normal layer settings.

## Reading the summary

- `input -> display` pairs the most recent dispatched input before a frame
  submission with Metal's display timestamp for that frame. Independent
  redraws can still coincide with input. [Metal's `presentedTime`](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)
- `each scroll -> first display` counts all dispatched scrolls, including
  those coalesced into a single frame. It times the first displayed frame
  submitted after each dispatch. This includes time spent covered. An event
  at a document boundary can also be followed by an unrelated redraw.
- `Markdown scroll range (points)` shows the observed viewport offsets and
  the initial scroll limit. Check that the README actually moved during a run.
- `main-thread stalls over 30 ms` breaks down time in signal delivery, queued
  work, animations and window updates. Negative start times indicate turns
  already underway when injection started.
- `post -> dispatch` includes the native queue and the work to deliver the
  event to NimKit.
- `drawable wait` measures `CAMetalLayer.nextDrawable`. A stalled frame is
  listed with its drawable wait, any acquisition failures and its start time
  relative to the workload. The stall report includes startup and other
  windows. Match each stall to its host before attributing a display gap
  to a blocked renderer.
- `renderer return -> display` measures the time from the renderer's return
  to Metal's display timestamp. The `present` trace event marks renderer
  return, as in the [terminal diagnostics](terminal-latency.md).
- `display gap` measures time between consecutive displayed frames of the
  target window. The probe counts drawables Metal reports as dropped and
  separately counts drawables whose callbacks were still missing at teardown.
- For `cover-scroll`, compare `companion update gap` with `companion display
  gap`. The first measures main-thread progress callbacks. The second measures
  when the progress bar actually updated onscreen. Check that `companion
  displayed` is nonzero. A missing gap with no presentation callbacks
  provides no evidence about progress bar smoothness.

Run probes one at a time. This example starts three busy loops per logical
core and stops them when the probe exits.

```sh
(
  set --
  trap 'kill "$@" 2>/dev/null; wait' EXIT
  for i in $(seq $(( $(sysctl -n hw.ncpu) * 3 ))); do
    /bin/sh -c 'while :; do :; done' &
    set -- "$@" "$!"
  done
  tests/benchmark_input_latency_native scroll readme /tmp/kosmo-scroll-loaded.jsonl
)
```

## Renderer priority

The initial comparison used an Apple Silicon Mac with a 120 Hz display and
two release-build runs per row. The timings are p50 / p99 in milliseconds,
ending at renderer return.

| Workload | Idle | 3 busy loops per core, before | After |
| --- | ---: | ---: | ---: |
| Hover, README open | 2.8 / 13 | 3.9 / 5.3 | 2.9 / 3.9 |
| Scroll README | 12.1 / 16.4 | 10.6 / 16–22 | 12.0 / 16.2 |

At default QoS the renderer completed 528–548 of 572 frames under load,
and 99th-percentile gaps between completions grew from 11 to 36 ms.
At user-interactive QoS it completed all 572, with p99 gaps of 12–13 ms.
The initial probe measured renderer completion. The extended probe below
also records when Metal reports a frame onscreen.

Hovering costs about 0.1 ms per event and 1.6 ms to build a frame. With a
README, a chat list or a busy occluded window, the renderer returns in 3–4 ms
at p50 after a changed row.

## Scrolling under CPU load

On an M3 Pro running macOS 15.7.9 with the 120 Hz built-in display, four
paired release runs scrolled the README with 36 shell loops running. The
comparison omitted the renderer priority call in the control build. The
injector used user-interactive priority throughout. The runs alternated which
build went first. Each row gives the range across runs.

| Measurement | Default renderer priority | User-interactive |
| --- | ---: | ---: |
| Displayed frames | 536–556 | 574–579 |
| Display gap, p99 | 25.0 ms | 8.34 ms |
| Each scroll to first display, p50 | 42.6–43.5 ms | 44.5–44.8 ms |
| Each scroll to first display, p99 | 64.9–71.6 ms | 48.6–48.8 ms |
| Renderer stalls over 30 ms per run | 4–7 | 0 |

All 600 scrolls reached dispatch in every run. The higher priority improved
frame consistency and tail latency. At that priority, median drawable
acquisition took about 6.2 ms and the median time from renderer return to
display was another 32.2 ms.

In three idle runs with two drawables, the newest input reached display in
35.9–36.1 ms at p50, compared with 44.0–44.2 ms with the default pool.
Displayed frame counts fell from 567–572 to 545–556. Disabling display
synchronization in a separate experiment produced uneven delivery with
29–30 ms p99 display gaps. Both settings remain benchmark experiments.

## Reproducing the one-second stall

The first traces had three isolated renderer stalls of 957–991 ms around
startup or activation. The extended probe captured two waits of about 1,002 ms
inside `CAMetalLayer.nextDrawable` during loaded scrolling. The layer returned
a drawable in both cases. Metal reported the preceding queued frames as
dropped and stopped reporting displayed frames for the rest of each run.

Covering the window while scrolling reproduced the wait. In three trials,
a short cover blocked acquisition for 275–290 ms.
The longer cover blocked acquisition for 1,000–1,003 ms. In earlier sustained
cover trials the call had started 6–9 ms before AppKit notified the app of
occlusion. Checking visibility when requesting a render would miss the wait
already in progress. The original startup stalls lack both drawable and
visibility data, so their trigger is still uncertain. [Metal layer drawable acquisition](https://developer.apple.com/documentation/quartzcore/cametallayer/nextdrawable%28%29)

## Keeping other windows responsive

NimKit starts a dedicated render thread for each top-level window when the
backend supports it. Popups and sheets share their owner's thread. Metal
still calls `nextDrawable`, so a covered window can stall its own renderer.
A separate top-level window can continue presenting frames.

The following comparison used the release build above on an M3 Pro running
macOS 15.7.9 at 120 Hz, with two runs per workload and the default drawable
pool. Both windows used interactive QoS. The scrolling window resumed
displaying frames after each cover in every run.

| Measurement | One shared thread | Per-window threads |
| --- | ---: | ---: |
| Longest covered-window drawable wait | 1,001–1,002 ms | 1,001–1,002 ms |
| Longest progress bar display gap | 1,025–1,033 ms | 42–58 ms |
| Progress bar frames displayed | 132–133 | 171–172 |
| Median input to display in uncovered `scroll` | 44.05–44.24 ms | 44.03–44.16 ms |

A separate startup probe opened twelve 280 × 80 windows in succession, each
with the same label as an existing window. In two runs, median first-frame
render time rose from 0.9–1.0 ms to 6.1–6.2 ms. New workers start with cold
text caches. This measures renderer work through return, including other
setup costs. Metal reported the first drawable as dropped in both
configurations. In a separate shared-thread run an explicit redraw 120 ms
after opening reached the display for all twelve windows.

### Earlier experiments with one shared renderer

In the two-window `cover-scroll` probe, a second, visible window animates a
progress bar every 32 ms. Covering the scrolling window for 1,320 ms left
the progress bar frozen for 1,025 ms even though its main-thread updates
continued. In two loaded runs the longest update gaps were 34 ms and the
longest display gaps were 1,017 and 1,033 ms. Both windows already used
the renderer priority fix.

A temporary prototype waited for a `CAMetalDisplayLink` callback before
submitting work for the scrolling window. The benchmark intercepted
`nextDrawable` and returned the callback's drawable to unmodified FigDraw.
The renderer could work on other windows while the covered window waited.
The longest progress bar display gap was 58 ms idle and 50 ms under load.
The scrolling window still had a gap while covered. In separate idle
scrolling trials the median time from the newest input to display increased
from about 44 to 45.5 ms.

The follow-up harness passed the drawable through
[FigDraw PR #140](https://github.com/elcritch/figdraw/pull/140) with
`renderer.ctx.withMetalDrawable(drawable)`. Two pairs of runs used 36 busy
loops. Both pairs dispatched all 600 scrolls per run, resumed displaying
the target after each cover and reproduced the change in renderer time.
One pair recorded no presentation callbacks for the companion window.
The other pair recorded the following maxima.

| Longest interval | Normal acquisition | Display link and supplied drawable |
| --- | ---: | ---: |
| Main-thread progress updates | 33.6 ms | 33.7 ms |
| Progress bar display gap | 1,025 ms | 33.3 ms |
| Scrolling window renderer time | 1,002 ms | 8.8 ms |

The PR provides the drawable handoff. The display link scheduler was
experimental and remains outside Merenda. The probe in this branch uses
normal drawable acquisition.

Check `visibility changes` for unexpected occlusion and confirm that the
target resumed displaying frames after both covers. Exclude runs where it
stayed hidden. An occasional separate 44–46 ms main-thread delay was spent
almost entirely in signal delivery. The responsible callback is unknown.
