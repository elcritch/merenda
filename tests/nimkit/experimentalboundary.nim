## Verify public protocols and the boundary around experimental views and layout internals.
import merenda/nimkit/view

static:
  doAssert declared(ViewProtocol)
  doAssert declared(ViewLifecycleProtocol)
  doAssert declared(ViewDrawingProtocol)
  doAssert declared(ViewLayoutProtocol)

import merenda/nimkit

static:
  doAssert not declared(viewBody)
  doAssert not declared(newDirectView)
  doAssert not declared(ViewSuperviewLifecycleSlots)
  doAssert not declared(markLocalNeedsDisplay)
  doAssert declared(BindingScope)
  doAssert declared(CollectionSigil)
  doAssert declared(ActionTarget)

import ./fixtures/experimentalimports
