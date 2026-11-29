protocol ViewDrawingProtocol:
  method drawsStyledBackground*(): bool {.optional.}
  method drawLevel*(): ZLevel {.optional.}
  method drawUnderlay*(context: DrawContext) {.optional.}
  method draw*(context: DrawContext) {.optional.}
  method drawOverlay*(context: DrawContext) {.optional.}
