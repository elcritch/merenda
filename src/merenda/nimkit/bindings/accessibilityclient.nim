## Client-side accessibility protocol descriptors and Nim syntax over the native ABI.
import merenda_nimkit_abi as abi
import ../accessibility/[events, requirements, values]
import ./sigilresponders
from sigils/selectors import ProtocolImplementation
from ../core import AutoMetric

export events, requirements, values, sigilresponders

type DefaultAccessibilityProtocol* = object
  ## The native implementation installed by default on a view.

proc init*(_: typedesc[DefaultAccessibilityProtocol]): ProtocolImplementation =
  abi.defaultAccessibilityImplementation()

proc orderedAccessibilityElements*(view: abi.View, includeRoot = false): seq[abi.View] =
  abi.orderedAccessibilityElements(view, includeRoot)

iterator accessibilityDescendants*(view: abi.View): abi.View =
  for element in abi.orderedAccessibilityDescendants(view):
    yield element

proc initPoint*(x = AutoMetric, y = AutoMetric): abi.Point =
  abi.initPoint(x, y)
