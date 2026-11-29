## Text storage, layout, editing, search, and text presentation widgets.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/text as wrapper
  import ./bindings/[textdefaults, textsignals]
  export textdefaults, textsignals
  import ./[responder, view]
  from merenda/nimkit/bindings/dynlib import nil
  export
    responder, view, dynlib.newTextField, dynlib.newLabel, dynlib.newTitleLabel,
    dynlib.newStatusLabel, dynlib.sendAction, dynlib.`action=`, dynlib.`target=`
  export wrapper except
    initViewFields, addSubviews, newHeadingLabel, newFormLabel, newTextField, newLabel,
    newTitleLabel, newStatusLabel, newView, pinEdges, contentLayoutGuide,
    newBindingScope, resumeBindings
else:
  import
    ./text/[
      fieldeditors, gaptextbuffers, iconlabels, markdownviews, matterhighlighting,
      monotextviews, searchcontrollers, syneditviews, syntaxhighlighting, texteditors,
      textfields, textlayout, textsnapshots, textstorage, texttypes,
      textviewintegrations, textviews,
    ]

  export
    fieldeditors, gaptextbuffers, iconlabels, markdownviews, matterhighlighting,
    monotextviews, searchcontrollers, syneditviews, syntaxhighlighting, texteditors,
    textfields, textlayout, textsnapshots, textstorage, texttypes, textviews

  export
    textviewintegrations.TextContextMenuRequest,
    textviewintegrations.textContextMenuRequest,
    textviewintegrations.contextualMenuForText,
    textviewintegrations.popUpTextContextMenu,
    textviewintegrations.openAttachmentDocument,
    textviewintegrations.openAttachmentDocumentAtIndex,
    textviewintegrations.saveSelectedTextDocument,
    textviewintegrations.selectedTextDraggingItems,
    textviewintegrations.beginDraggingSelectedText
