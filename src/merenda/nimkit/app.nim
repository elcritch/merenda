## Applications, windows, documents, and their controllers.
import ./app/collectionsigils
export collectionsigils

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/app as wrapper
  import ../foundation/undomanagers
  import ./app/animationtypes
  from ./app/controllerclasses import DefaultMaximumRecentDocumentCount
  export undomanagers except newUndoManager, UndoManagerEvents, stateDidChange
  export animationtypes, DefaultMaximumRecentDocumentCount, wrapper
else:
  import
    ./app/[
      animationproperties, animations, application, diagnostics, documentcontrollers,
      documents, dragging, modelcontrollers, notifications, panels, pasteboards,
      settings, undonotifications, userdefaults, viewcontrollers, windowcontrollers,
      windoweffects, windows, workspaces,
    ]

  export
    animationproperties, animations, application, diagnostics, documentcontrollers,
    documents, dragging, modelcontrollers, notifications, panels, pasteboards, settings,
    undonotifications, userdefaults, viewcontrollers, windowcontrollers, windoweffects,
    windows, workspaces
