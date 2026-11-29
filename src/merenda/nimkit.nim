## NimKit application, view, widget, and drawing APIs.
when defined(merenda.nimkitDynlib):
  import ./nimkit/bindings/dynlib
  export dynlib
else:
  import
    ./nimkit/[
      accessibility, app, containers, controls, core, debug, drawing, interaction,
      resources, responder, tables, terminal, text, themes, view,
    ]

  export
    accessibility, app, containers, controls, core, debug, drawing, interaction,
    resources, responder, tables, terminal, text, themes, view

  # Join workers before the imported modules' globals are destroyed.
  from ./nimkit/app/workerlifecycle import NimkitBackgroundWorkerLifetime
  var nimkitLifetime {.used.}: NimkitBackgroundWorkerLifetime
