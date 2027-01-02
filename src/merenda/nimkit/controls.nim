## Controls, cells, menus, pickers, and search bars.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_controls"
  else:
    include merenda_nimkit_controls
  import ./controls/searchbaroptions
  export searchbaroptions
else:
  import ./controls/controls as controlBase
  import
    ./controls/[
      buttons, cells, chips, colorpicker, comboboxes, datepickers, daterangepickers,
      dialogbuttonboxes, dropzones, fontpickers, matrices, menus, popuplists,
      progressindicators, searchbars, searchbuttons, segmentedcontrols, sliders,
      steppers, switchbuttons, tagpickers, tokenfields,
    ]

  export
    controlBase, buttons, cells, chips, colorpicker, comboboxes, datepickers,
    daterangepickers, dialogbuttonboxes, dropzones, fontpickers, matrices, menus,
    popuplists, progressindicators, searchbars, searchbuttons, segmentedcontrols,
    sliders, steppers, switchbuttons, tagpickers, tokenfields
