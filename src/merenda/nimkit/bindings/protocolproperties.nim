## Concrete ABI entry points for Sigils properties.
import sigils/selectors

template nativeProperty*(receiver, valueType: typedesc, getter, setter: untyped) =
  proc getter*(item: receiver): valueType =
    item.send(getter(), ())

  proc setter*(item: receiver, value: valueType) =
    discard item.send(setter(), value)
