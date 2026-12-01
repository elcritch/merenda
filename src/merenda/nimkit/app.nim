## Applications, windows, documents, and their controllers.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_app
  import sigils/reactive
  import ./app/[animationtime, panelresponses, pasteboardnames]
  import ./bindings/dynlibclient

  export reactive, animationtime, panelresponses, pasteboardnames, dynlibclient
  export merenda_nimkit_app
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
