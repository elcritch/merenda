## NimKit application, view, widget, and drawing APIs.
import
  ./nimkit/[
    accessibility, app, containers, controls, core, debug, drawing, interaction,
    resources, responder, tables, terminal, text, themes, view,
  ]

export
  accessibility, app, containers, controls, core, debug, drawing, interaction,
  resources, responder, tables, terminal, text, themes, view

when not defined(merendaNimkitDynlib):
  # Join workers before the imported modules' globals are destroyed.
  from ./nimkit/app/workerlifecycle import NimkitBackgroundWorkerLifetime
  var nimkitLifetime {.used.}: NimkitBackgroundWorkerLifetime

when defined(binnyNativeDynlibProducer):
  import ./nimkit/[devcontrol, directviews]
