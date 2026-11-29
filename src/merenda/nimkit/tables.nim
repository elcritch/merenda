## Table views, columns, models, selection, editing, and saved table state.

import ./tables/tableselectionvalues

export tableselectionvalues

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
