## Text storage, layout, editing, search, and text presentation widgets.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_text
  export merenda_nimkit_text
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
