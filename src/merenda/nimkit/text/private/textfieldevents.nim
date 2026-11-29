protocol TextFieldEvents:
  proc textDidChange*(textField: TextFieldSignalSource, sender: DynamicAgent) {.signal.}
  proc dropdownIndicatorPressed*(
    textField: TextFieldSignalSource, sender: DynamicAgent
  ) {.signal.}
