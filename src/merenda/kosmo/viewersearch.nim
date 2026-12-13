## Kosmo document search using NimKit's reusable search controller.

import merenda/nimkit/[text, view]
import ./searchbar
export
  searchbar, TextSearchLocation, TextSearchAdapter, TextSearchController,
  plainSearchRanges, searchVisible, refreshSearch, findNext, dismissSearch, showSearch,
  handleSearchKey, replaceMatch, newTextSearchController, searchMatchCount,
  selectedSearchMatch, close, errorMessage, revealTextMatch, textViewSearchAdapter,
  text.searchmatching, TextSearchHostProtocol, textSearchSources, revealTextSearchMatch,
  clearTextSearchMatch

type
  KosmoViewerMatch* = TextSearchLocation
  KosmoViewerSearch* = TextSearchController

proc newKosmoViewerSearch*(host: View, subject: string): KosmoViewerSearch =
  newTextSearchController(host, subject)
