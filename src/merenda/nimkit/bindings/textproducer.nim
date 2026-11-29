## Concrete entry points for text protocol dispatch.
import ../../nimkit as kit
import ./protocolproperties

proc stringValue*(field: kit.TextField): string =
  kit.stringValue(field)

proc `stringValue=`*(field: kit.TextField, value: string) =
  kit.`stringValue=`(field, value)

nativeProperty(kit.TextField, kit.Color, textColor, `textColor=`)
nativeProperty(kit.TextField, bool, editable, `editable=`)
nativeProperty(kit.TextField, bool, selectable, `selectable=`)
nativeProperty(kit.TextField, kit.TextAlignment, alignment, `alignment=`)
nativeProperty(kit.TextField, string, placeholder, `placeholder=`)
