## Verify public protocols and the boundary around experimental views and layout internals.
import merenda/nimkit/view

static:
  doAssert declared(ViewProtocol)
  doAssert declared(ViewLifecycleProtocol)
  doAssert declared(ViewDrawingProtocol)
  doAssert declared(ViewLayoutProtocol)

from merenda/nimkit/core import color
import merenda/nimkit/drawing

static:
  doAssert compiles(
    block:
      var context: DrawContext
      let view = newView()
      context.addRectangle(view.bounds, fill(color(0.18, 0.32, 0.55)))
  )

import merenda/nimkit

static:
  doAssert not declared(viewBody)
  doAssert not declared(newDirectView)
  doAssert not declared(ViewSuperviewLifecycleSlots)
  doAssert not declared(markLocalNeedsDisplay)
  doAssert not declared(installTableDrawingProtocols)
  doAssert declared(BindingScope)
  doAssert declared(CollectionSigil)
  doAssert declared(ActionTarget)

from merenda/nimkit/accessibility/accessibilityprotocols import nil
from merenda/nimkit/tables/tableviews import nil

static:
  doAssert declared(accessibilityprotocols.Responder)
  doAssert declared(accessibilityprotocols.ViewTrackingArea)
  doAssert declared(tableviews.installTableDrawingProtocols)

import ./fixtures/experimentalimports
