## Applications, windows, documents, and their controllers.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/app as wrapper
  import
    ./app/
      [animations, documentcontrollers, documents, viewcontrollers, windowcontrollers]
  import ./bindings/appdefaults
  export
    animations, appdefaults, documentcontrollers, documents, viewcontrollers,
    windowcontrollers
  from merenda/nimkit/bindings/dynlib import nil
  export dynlib.newWindow, dynlib.runWindow
  export wrapper except
    newWindow, runWindow, showWindow, newAnimation, stopAnimation, newFrameAnimation,
    newAlphaValueAnimation, initDocument, newDocument, initViewController,
    newViewController, initWindowController, newWindowController,
    initDocumentController, newDocumentController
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
