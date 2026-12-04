## Kosmo document search using NimKit's reusable search controller.

import ../nimkit as nimkit
import ../nimkit/text/searchcontrollers
export searchcontrollers

type
  KosmoViewerMatch* = TextSearchLocation
  KosmoViewerSearch* = TextSearchController

proc newKosmoViewerSearch*(host: nimkit.View, subject: string): KosmoViewerSearch =
  newTextSearchController(host, subject)
