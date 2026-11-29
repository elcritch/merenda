## Concrete entry points for text protocol dispatch.
import ../../nimkit as kit

proc stringValue*(field: kit.TextField): string =
  kit.stringValue(field)

proc `stringValue=`*(field: kit.TextField, value: string) =
  kit.`stringValue=`(field, value)
