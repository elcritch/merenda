## Concrete procedure signatures for properties implemented by NimKit's Sigils protocols.
template nativeProperty*(receiver, valueType: typedesc, getter, setter: untyped) =
  proc getter*(item: receiver): valueType =
    kit.getter(item)

  proc setter*(item: receiver, value: valueType) =
    kit.setter(item, value)
