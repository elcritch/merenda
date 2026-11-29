## Applications, windows, documents, and their controllers.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/app as wrapper
  from merenda/nimkit/bindings/dynlib import newWindow, runWindow
  export newWindow, runWindow
  export wrapper except newWindow, runWindow
else:
  import
    ./app/[
      animationproperties, animations, application, collectionsigils, diagnostics,
      documentcontrollers, documents, dragging, modelcontrollers, notifications, panels,
      pasteboards, settings, undonotifications, userdefaults, viewcontrollers,
      windowcontrollers, windoweffects, windows, workspaces,
    ]

  export
    animationproperties, animations, application, collectionsigils, diagnostics,
    documentcontrollers, documents, dragging, modelcontrollers, notifications, panels,
    pasteboards, settings, undonotifications, userdefaults, viewcontrollers,
    windowcontrollers, windoweffects, windows, workspaces
