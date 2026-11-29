## Concrete entry points for view protocol dispatch.
import ../../nimkit as kit
import ./protocolproperties

proc addSubview*(view, child: kit.View) =
  kit.addSubview(view, child)

proc subviews*(view: kit.View): seq[kit.View] =
  kit.subviews(view)

nativeProperty(kit.View, kit.Rect, frame, `frame=`)
nativeProperty(kit.View, kit.Rect, bounds, `bounds=`)
nativeProperty(kit.View, float32, alphaValue, `alphaValue=`)
nativeProperty(kit.View, kit.Color, backgroundColor, `backgroundColor=`)
nativeProperty(kit.View, bool, clipsToBounds, `clipsToBounds=`)
nativeProperty(kit.View, seq[kit.BoxShadow], shadow, `shadow=`)
nativeProperty(kit.View, string, identifier, `identifier=`)
nativeProperty(kit.View, bool, hidden, `hidden=`)
nativeProperty(kit.View, bool, needsDisplay, `needsDisplay=`)
nativeProperty(kit.View, string, toolTip, `toolTip=`)
nativeProperty(kit.View, set[kit.ViewProperty], properties, `properties=`)
