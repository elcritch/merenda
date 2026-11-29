## Applications, windows, documents, and their controllers.
import ./app/collectionsigils
export collectionsigils

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/app as wrapper
  import ../foundation/undomanagers
  import ./app/animationtypes
  export undomanagers except newUndoManager
  export animationtypes, wrapper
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

  when defined(binnyNativeDynlibProducer):
    import binny/native_dynlib/declarations
    nativeNim:
      client:
        from merenda/nimkit/app/controllerclasses import
          DocumentCloseReviewAction, DefaultMaximumRecentDocumentCount
        export DocumentCloseReviewAction, DefaultMaximumRecentDocumentCount
    from sigils/binny import exportProtocols
    exportProtocols(
      UserDefaultsProvider, ViewControllerLoading, ViewControllerDelegate,
      ViewControllerEvents, DocumentControllerFactory, DocumentControllerReview,
      DocumentControllerEvents, DocumentFileProtocol, DocumentWindowProtocol,
      DocumentDelegate, DocumentEvents, WindowControllerLoading,
      WindowControllerDelegate, WindowControllerEvents,
    )
