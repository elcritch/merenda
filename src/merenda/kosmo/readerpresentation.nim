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

func compactReaderStyle*(style: MarkdownStyle): MarkdownStyle =
  ## A compact heading scale relative to body text. Item titles (H3) read as
  ## list rows, and demoted description headings (H4-H6) stay near body size.
  const scale = [1.5'f32, 1.25'f32, 1.15'f32, 1.08'f32, 1.0'f32, 0.93'f32]
  result = style
  for index, factor in scale:
    result.headingFontSizes[index] = style.bodyFontSize * factor
