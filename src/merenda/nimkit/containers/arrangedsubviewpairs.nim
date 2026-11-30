## Shared conversion of `(view, sizingPolicy)` pairs for `addArrangedSubview`.

func toArrangedSubview*[T: View | typeof(nil)](
    item: (T, StackViewSizingPolicy)
): ArrangedSubview =
  ## Converts a `(view, sizingPolicy)` pair to an arranged input.
  ArrangedSubview(view: item[0], sizingPolicy: item[1])
