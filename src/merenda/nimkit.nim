## NimKit application, view, widget, and drawing APIs.
## Each area supplies the same import path in static and shared-library builds.

import
  ./nimkit/[
    accessibility, app, containers, controls, core, debug, drawing, interaction,
    resources, responder, tables, terminal, text, themes, view,
  ]

export
  accessibility, app, containers, controls, core, debug, drawing, interaction,
  resources, responder, tables, terminal, text, themes, view

when not defined(merendaNimkitDynlib) and
    (not defined(features.merenda.dynlib) or defined(merendaBuildingNimkit)):
  from ./nimkit/drawing/svgviews import SvgView, newSvgView
  export SvgView, newSvgView

  # Join workers before the imported modules' globals are destroyed.
  from ./nimkit/app/workerlifecycle import NimkitBackgroundWorkerLifetime
  var nimkitLifetime {.used.}: NimkitBackgroundWorkerLifetime
