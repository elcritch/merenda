## Text storage, layout, editing, search, and text presentation widgets.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/text as wrapper
  import ./[responder, view]
  from merenda/nimkit/bindings/dynlib import
    newTextField, newLabel, newTitleLabel, newStatusLabel, sendAction, `action=`,
    `target=`
  export
    responder, view, newTextField, newLabel, newTitleLabel, newStatusLabel, sendAction,
    `action=`, `target=`
  export wrapper except
    newTextField, newLabel, newTitleLabel, newStatusLabel, newView, pinEdges,
    contentLayoutGuide, newBindingScope, resumeBindings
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
