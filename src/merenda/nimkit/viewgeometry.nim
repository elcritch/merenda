## Apply container-owned frames outside the usual layout callbacks.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  from "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_viewgeometry" import
    setFrameFromLayout
else:
  from ./view/viewgeometry import setFrameFromLayout

export setFrameFromLayout
