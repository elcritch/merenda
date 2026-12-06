## Shared compile-time indexing for layout anchors.
from ../themes/stylevalues import horizontal, vertical

const
  ViewXAxisAnchors = {atLeft, atRight, atLeading, atTrailing, atCenterX}
  ViewYAxisAnchors = {atTop, atBottom, atCenterY}

proc `[]`*(view: View, anchor: static[LayoutAttribute]): auto =
  when anchor in ViewXAxisAnchors:
    return initXAxisAnchor(view, anchor)
  elif anchor in ViewYAxisAnchors:
    return initYAxisAnchor(view, anchor)
  elif anchor in {atWidth, atHeight}:
    return initDimensionAnchor(view, anchor)
  else:
    {.
      error:
        "Invalid LayoutAttribute in view[] indexing; use one of atLeft, atRight, atLeading, atTrailing, atTop, atBottom, atCenterX, atCenterY, atWidth, atHeight."
    .}

proc `[]`*(guide: LayoutGuide, anchor: static[LayoutAttribute]): auto =
  let
    guideInsets = guide.insets()
    offset =
      case anchor
      of atLeft, atLeading:
        guideInsets.left
      of atRight, atTrailing:
        -guideInsets.right
      of atTop:
        guideInsets.top
      of atBottom:
        -guideInsets.bottom
      of atCenterX:
        (guideInsets.left - guideInsets.right) / 2.0
      of atCenterY:
        (guideInsets.top - guideInsets.bottom) / 2.0
      of atWidth:
        -guideInsets.horizontal
      of atHeight:
        -guideInsets.vertical
      else:
        0.0'f32
  when anchor in ViewXAxisAnchors:
    return initXAxisAnchor(guide.owningView(), anchor, offset)
  elif anchor in ViewYAxisAnchors:
    return initYAxisAnchor(guide.owningView(), anchor, offset)
  elif anchor in {atWidth, atHeight}:
    return initDimensionAnchor(guide.owningView(), anchor, offset)
  else:
    {.
      error:
        "Invalid LayoutAttribute in guide[] indexing; use one of atLeft, atRight, atLeading, atTrailing, atTop, atBottom, atCenterX, atCenterY, atWidth, atHeight."
    .}
