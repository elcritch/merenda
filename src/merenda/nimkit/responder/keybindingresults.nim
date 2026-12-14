## Results of applying a JSON shortcut map.

type KeyBindingJsonResult* = object
  ## Outcome of applying a JSON command-to-shortcut map.
  applied*: int
  errors*: seq[string]

func succeeded*(outcome: KeyBindingJsonResult): bool =
  outcome.errors.len == 0
