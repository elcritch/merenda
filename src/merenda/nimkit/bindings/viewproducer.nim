## Concrete entry points for view protocol dispatch.
import ../../nimkit as kit

proc addSubview*(view, child: kit.View) =
  kit.addSubview(view, child)

proc subviews*(view: kit.View): seq[kit.View] =
  kit.subviews(view)
