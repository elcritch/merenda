from figdraw import asSeq, dkFilledQuad, x, y, FigIdx
import std/unittest
import merenda/nimkit
import merenda/nimkit/plots

suite "NimKit plots":
  test "a nonzero domain projects from the lower left into a translated frame":
    let plot = initPlot2D(rect(30, 20, 200, 80), -60, 0, 10, 50)
    check plot.project(initPoint(-60, 10)) == initPoint(30, 100)
    check plot.project(initPoint(-15, 40)) == initPoint(180, 40)
    check plot.project(initPoint(10, 80)) == initPoint(230, 20)
    expect ValueError:
      discard initPlot2D(rect(0, 0, 50, 50), 0, 0, 0, 1)

  test "stacked area strips fill between curves in drawable-local coordinates":
    let
      context = initDrawContext()
      plot = initPlot2D(rect(30, 20, 200, 80), 0, 1, 0, 100)
      upper = [initPoint(0, 75), initPoint(1, 100)]
      lower = [initPoint(0, 25), initPoint(1, 50)]
    let bounds = rect(0, 0, 320, 160)
    context.beginDraw(
      FigIdx(-1), FigIdx(-1), initPoint(0, 0), bounds, bounds, initAppearance()
    )
    context.drawAreaPlot(plot, upper, color(1, 0, 0), lower)
    let list = context.renderList()
    require list.nodes.len > 0
    let ops = list.nodes[^1].drawOps.asSeq
    require ops.len == 1
    require ops[0].kind == dkFilledQuad
    let corners = ops[0].quadVertices
    check corners[0].x == 0 and corners[0].y == 20
    check corners[2].x == 200 and corners[2].y == 40
    expect ValueError:
      context.drawAreaPlot(plot, upper, color(1, 0, 0), [lower[1]])
