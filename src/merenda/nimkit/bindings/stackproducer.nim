## Concrete entry points for containers protocol dispatch.
import ../../nimkit as kit

proc `spacing=`*(stack: kit.StackView, spacing: float32) =
  kit.`spacing=`(stack, spacing)

proc `distribution=`*(stack: kit.StackView, distribution: kit.StackViewDistribution) =
  kit.`distribution=`(stack, distribution)

proc `edgeInsets=`*(stack: kit.StackView, insets: kit.EdgeInsets) =
  kit.`edgeInsets=`(stack, insets)
