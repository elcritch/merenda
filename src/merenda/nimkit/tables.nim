## Table views, columns, models, selection, editing, and saved table state.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/tables as wrapper
  export wrapper
else:
  import ./tables/[tablecore, tableviews]

  export tableviews except
    initTableBaseChild, initTableModelStorage, initTableContentView,
    initTableScrollView, installTableColumnProtocol, installTableDrawingProtocols,
    installTableLayoutProtocol, syncHeaderTrackingAreas, syncTableScrollChrome,
    tableViewportGeometryChanged, installFieldEditorOnSurface,
    installTableCellEditingProtocols, installTableCellSelectionProtocol,
    installTableMouseHitPolicy, installTableStateProtocols
  export
    tablecore.TableViewDataSource, tablecore.TableViewDelegate,
    tablecore.TableViewEvents, tablecore.TableViewEditingProtocol,
    tablecore.TableViewColumnProtocol, tablecore.TableViewSelectionProtocol,
    tablecore.TableViewDraggingProtocol, tablecore.TableViewPersistenceProtocol,
    tablecore.TableViewStateProtocol, tablecore.TableViewStateStorageProtocol

  when defined(binnyNativeDynlibProducer):
    import binny/native_dynlib/declarations
    nativeNim:
      client:
        from merenda/nimkit/containers/rowstates import RowState
        from merenda/nimkit/core/events import MouseEvent
        from merenda/nimkit/core/types import CellHitPolicy, Point, Rect
    from sigils/binny import exportProtocols
    exportProtocols(TableViewDataSource, TableViewDelegate, TableViewSelectionProtocol)
