## Table views, columns, models, selection, editing, and saved table state.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/tables as wrapper
  from ./bindings/dynlib import nil
  export dynlib.newTableView, dynlib.newTableColumn, dynlib.reloadData
  export wrapper except newTableView, newTableColumn, reloadData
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
