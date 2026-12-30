# Plotting in a NimKit view

Import `merenda/nimkit/plots` alongside `merenda/nimkit`. These helpers run
in the client with either static or shared NimKit and draw into the current
`DrawContext`. They follow the bottom-left coordinate convention of FigDraw's
[`siwin_graph_bottom_left` example](https://github.com/elcritch/figdraw/blob/ba6fdef0ebc4cf36dd2001ed01d6ba315675609a/examples/siwin_graph_bottom_left.nim).

Inside a view's `draw` method, use the local bounds to create a plot. For
example, these three samples span the previous minute at 0–100 percent.

```nim
let
  plot = initPlot2D(view.bounds(), -60, 0, 0, 100)
  samples = [initPoint(-60, 20), initPoint(-30, 75), initPoint(0, 40)]
context.drawGrid(plot, color(0.9, 0.9, 0.9), rows = 4, columns = 6)
context.drawAreaPlot(plot, samples, color(0.3, 0.3, 1, 0.2))
context.drawLinePlot(plot, samples, color(0.3, 0.3, 1))
```

The x and y ranges must increase. `plot.project(point)` clamps to the frame
and converts to view coordinates for placing labels. Pass samples in increasing
x order. To stack areas, pass the lower curve as `base` and the cumulative
upper curve as `samples` with matching x coordinates. Each strip uses one
filled quadrilateral between consecutive samples.

For a circular gauge use `context.drawRing(frame, fraction, ink, track)`,
with a fraction from zero to one. See [Loadline-Nk](../apps/loadline/charts.nim)
for examples of all three chart types.

## Animating gauges

Import `merenda/nimkit/transitions` and `std/monotimes`. Store a
`FloatTransition` per gauge and one `Animation` per view. Create the animation
once with `newRedrawAnimation(view, 500.ms)`. When a reading arrives, update
the target and restart the redraw schedule.

```nim
let now = getMonoTime()
view.gauge.retarget(reading, 500.ms, easeOutTiming(), now)
app.stopAnimation(view.redraw)
app.startAnimation(view.redraw)
```

In `draw`, read `view.gauge.valueAt(getMonoTime())`. Use the same timestamp
for all gauges in a frame. A new target starts from the interpolated value.
An unchanged target keeps its original deadline. Use a zero duration to
apply a value immediately. The redraw duration should cover the longest
transition in the view. Keep the original samples for labels and history.
