# Loadline-Nk

Run the built app with `./apps/loadline/loadline-nk` from the repository root.

Build with `atlas install -tuk` and `nim c -r apps/loadline/loadline.nim`.
For the NimKit shared library, run these commands from the repository root.
Rebuild the library once to pick up the table input bindings.

```sh
nim buildDynlib
nim c -r -d:merenda.nimkitDynlib apps/loadline/loadline.nim
```

Run `atlas-run tests apps.nim` for the application models.

1. Reuse Mark Richman's MIT-licensed Loadline Nim modules directly. Keep
   sysinfo, sensors, process access, formatting, TUI and metrics in Atlas.
2. Replace the JavaScript process filter, ordering and history with a Nim
   model in monitor/. Check synthetic snapshots in tests/apps/loadline.nim.
3. Replace webview dispatch with a worker and a NimKit main-thread timer.
   Render the charts and table in the native window.
4. Compare CLI output and the dump schema against the pinned executable.
   Live counters, timestamps and processes vary between samples.

All eleven upstream test files continue to test the original Nim modules
directly. On this Mac the baseline was 114 passes and one failure in
tsysinfo.nim:154 (no average CPU frequency). Keep that reading optional.

## Using the dashboard

Choose a sampling interval from 0.1s to 5s in the toolbar. The experimental
0.1s option requests ten samples per second. Slow queries can reduce the
actual rate because the app runs one sample at a time.
The temperature unit and theme buttons cycle through the options. The first
launch uses the light theme.
Use Hardware for a breakdown of cores, graphics adapters and mounted volumes.
The top-right button shows the current mode. Click Animate to switch to
Static for immediate meter updates. Click Static to turn animations back on.
Sampling, chart history and process smoothing continue unchanged.
Open Window → Merenda Settings to adjust appearance, typography and scrolling.
On macOS, use Command-Comma for Settings and Command-Q to quit Loadline-Nk.
Press Space to pause or resume sampling. While editing the process filter,
Space inserts a space.
Drag the divider below the graphs to resize the process list. Expand hides
the graphs and Restore returns to the previous divider position.
Select Smoothed to average CPU, resident memory and Disk I/O with a four-second
exponential half-life. Small fluctuations update the numbers without moving
the rows. Each sort key changes once the average moves by at least 8% or one
percentage point for CPU, 2% or 1 MiB for memory, and 10% or 4 KiB/s for disk
I/O, whichever threshold is larger. Turn smoothing off for exact live sorting. Details always shows the latest sample.
Click a column heading to sort, or switch to Tree to keep matching processes
under their parents. Command line and Ports opt into additional OS queries and
extend the filter. Double-click a process for its details. Quit and Force Quit
ask for confirmation and pass both the displayed name and PID to Loadline.

Run the executable with `--dump`, `--tui` or `--serve` for the headless modes.
The metrics server defaults to loopback. Use `--help` for the remaining flags.

## Differences from upstream

- NimKit owns the window and menus. Settings live in the Merenda folder under
  the Nim configuration directory, separate from the upstream app.
- The dashboard charts the last 60 seconds with [NimKit plots](../../docs/plots.md). It charts the first GPU and shows all GPUs
  in Hardware. Process details open as a snapshot in a scrollable window.
- The webview-specific tray and background mode, web inspector and TypeScript
  bridge are omitted. Closing the last window exits the application.
