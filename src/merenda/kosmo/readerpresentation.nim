## Presentation contract shared by Kosmo rich-text readers.
import std/options
import merenda/nimkit/[text, view]
import ./themetargets

protocol KosmoReaderPresentationProtocol:
  method readerThemeTarget*(): Option[KosmoThemeTarget]
  method applyReaderStyle*(style: MarkdownStyle)

proc readerTarget*(view: View): Option[KosmoThemeTarget] =
  ## Ordinary views do not participate in reader presentation.
  if not view.isNil and view.respondsTo(readerThemeTarget()):
    result = view.readerThemeTarget()
