## Applications, windows, documents, and their controllers.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_app
  import ./app/settingsidentifiers
  export settingsidentifiers
  import sigils/reactive
  from sigils/selectors import DynamicAgent
  from sigils/threadBase import
    defaultExceptionHandler, getCurrentSigilThread, hasLocalSigilThread, pollAll
  from sigils/threadDefault import startLocalThreadDefault
  import ./app/[animationtime, panelresponses, pasteboardnames]
  from ./core/types import Point, Rect
  include ./app/dynlibclient

  export reactive, animationtime, panelresponses, pasteboardnames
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
