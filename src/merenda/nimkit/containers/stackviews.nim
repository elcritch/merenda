when defined(merendaNimkitDynlib):
  from ../view/viewclasses import View
  from ../core/types import LayoutAxis
  from ../themes/appearancevalues import EdgeInsets
else:
  import std/[tables, sets]

  import sigils/core

  import ../core/selectors
  import ../debug/viewprofiling
  import ../themes
  import ../core/types
  from ../view/viewgeometry import applyLayoutFrame, releaseContainerFrame
  import ../view/views

  export views

type
  StackViewAlignment* = enum
    svaFill
    svaLeading
    svaCenter
    svaTrailing

  StackViewDistribution* = enum
    svdFill
    svdFillEqually
    svdNatural
    svdEqualSpacing

  StackViewSizingPolicy* = enum
    ## Controls how one arranged subview uses the stack's available dimensions.
    svspAutomatic
    svspFillAvailableWidth
    svspFillAvailableSpace

  ArrangedSubview* = object
    ## One input to `addArrangedSubview`, with a per-view sizing policy.
    view*: View
    sizingPolicy*: StackViewSizingPolicy

  StackView* = ref object of View
    xArrangedSubviews: seq[View]
    xArrangedSubviewSizing: seq[StackViewSizingPolicy]
    xOrientation: LayoutAxis
    xSpacing: float32
    xEdgeInsets: EdgeInsets
    xAlignment: StackViewAlignment
    xDistribution: StackViewDistribution

when not defined(merendaNimkitDynlib):
  include ./private/stackviewsimpl
