from ./stylevalues import initStyleSelector

proc setStyle*[T](
    appearance: var Appearance,
    selector: StyleSelector,
    key: StyleKey[T],
    value: StyleValue,
) =
  var builder = initThemeBuilder(appearance.theme)
  builder.setStyle(selector, string(key), value)
  appearance.theme = builder.finish()

proc setStyle*[T](
    appearance: var Appearance, role: StyleRole, key: StyleKey[T], value: StyleValue
) =
  appearance.setStyle(initStyleSelector(role), key, value)
