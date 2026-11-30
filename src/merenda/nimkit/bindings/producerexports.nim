## Producer-only procs for NimKit APIs that Sigils generates as templates.
## Binny exports procs, so the shared library re-exposes these entry points.
import ../containers/stackviews
import ../view/[viewbase, viewprotos]

proc `spacing=`*(stack: StackView, spacing: float32) =
  stackviews.`spacing=`(stack, spacing)

proc addSubview*(view, child: View) =
  viewprotos.addSubview(view, child)
