## Concrete entry points for containers protocol dispatch.
import ../../nimkit as kit

proc `spacing=`*(stack: kit.StackView, spacing: float32) =
  kit.`spacing=`(stack, spacing)
