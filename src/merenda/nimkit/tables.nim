## Table views, columns, models, selection, editing, and saved table state.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_tables"
  else:
    include merenda_nimkit_tables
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
