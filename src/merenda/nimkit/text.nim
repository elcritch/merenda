## Text storage, layout, editing, search, and text presentation widgets.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_text
  import ./text/[matterhighlighting, searchmatching, syntaxhighlighting]
  export matterhighlighting, searchmatching, syntaxhighlighting

  const AllMonoTextRawEvents* =
    {low(MonoTextRawEventKind) .. high(MonoTextRawEventKind)}
  type MonoTextRowProvider* =
    proc(row: int, builder: var MonoTextRowBuilder) {.closure.}

else:
  import
    ./text/[
      fieldeditors, gaptextbuffers, htmlviews, iconlabels, markdownviews,
      matterhighlighting, monotextviews, searchcontrollers, syneditviews,
      syntaxhighlighting, texteditors, textfields, textlayout, textsnapshots,
      textstorage, texttypes, textviewintegrations, textviews,
    ]

  export
    fieldeditors, gaptextbuffers, htmlviews, iconlabels, markdownviews,
    matterhighlighting, monotextviews, searchcontrollers, syneditviews,
    syntaxhighlighting, texteditors, textfields, textlayout, textsnapshots, textstorage,
    texttypes, textviews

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
