## Controls, cells, menus, pickers, and search bars.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/controls as wrapper
  import ./[responder, view]
  from merenda/nimkit/bindings/dynlib import nil
  from ./core import ButtonType, ButtonState
  export
    responder, view, ButtonType, ButtonState, dynlib.newButton, dynlib.newCheckBox,
    dynlib.newRadioButton, dynlib.newStackView, dynlib.newComboBox, dynlib.newSlider,
    dynlib.newProgressIndicator, dynlib.newColorWell, dynlib.newPopupColorWell,
    dynlib.newStepper, dynlib.newSwitchButton
  export wrapper except
    initViewFields, addSubviews, newComboBox, newSlider, newProgressIndicator,
    newColorWell, newPopupColorWell, newStepper, newSwitchButton, newButton,
    newCheckBox, newRadioButton, newStackView, newView, pinEdges, contentLayoutGuide,
    newBindingScope, resumeBindings
else:
  import ./controls/controls as controlBase
  import
    ./controls/[
      buttons, cells, chips, colorpicker, comboboxes, datepickers, daterangepickers,
      dialogbuttonboxes, fontpickers, matrices, menus, popuplists, progressindicators,
      searchbars, segmentedcontrols, sliders, steppers, switchbuttons, tagpickers,
      tokenfields,
    ]

  export
    controlBase, buttons, cells, chips, colorpicker, comboboxes, datepickers,
    daterangepickers, dialogbuttonboxes, fontpickers, matrices, menus, popuplists,
    progressindicators, searchbars, segmentedcontrols, sliders, steppers, switchbuttons,
    tagpickers, tokenfields
