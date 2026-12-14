## Apply container-owned frames outside the usual layout callbacks.

when defined(merendaNimkitDynlib):
  from merenda_nimkit_viewgeometry import setFrameFromLayout
else:
  from ./view/viewgeometry import setFrameFromLayout

export setFrameFromLayout
