## Search bar dimensions and callbacks shared with library clients.

const
  SearchBarWidth* = 520.0'f32
  SearchBarHeight* = 48.0'f32
  SearchBarInset* = 16.0'f32

type
  SearchQueryAction* = proc(query: string) {.closure.}
  SearchAction* = proc() {.closure.}
