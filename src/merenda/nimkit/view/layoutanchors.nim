## Layout anchors and constraint expressions shared by apps and the solver.
from ../responder/responderclasses import `target=`
import ../core/types
from ../themes/appearancevalues import EdgeInsets, insets, horizontal, vertical
from ./viewclasses import View, LayoutConstraint

type
  LayoutEdge* = enum
    leLeft
    leTop
    leRight
    leBottom

  LayoutEdges* = set[LayoutEdge]

  LayoutXAxisAnchor* = object
    xItem: View
    xAttribute: LayoutAttribute
    xOffset: float32

  LayoutYAxisAnchor* = object
    xItem: View
    xAttribute: LayoutAttribute
    xOffset: float32

  LayoutDimensionAnchor* = object
    xItem: View
    xAttribute: LayoutAttribute
    xOffset: float32

  LayoutConstraintExpression*[A] = object
    xFirstItem: View
    xFirstAttribute: LayoutAttribute
    xRelation: LayoutRelation
    xSecondItem: View
    xSecondAttribute: LayoutAttribute
    xFirstOffset: float32
    xSecondOffset: float32
    xConstant: float32

  LayoutGuide* = object
    xOwningView: View
    xInsets: EdgeInsets

const AllLayoutEdges* = {leLeft, leTop, leRight, leBottom}

proc item*(anchor: LayoutXAxisAnchor): View =
  anchor.xItem

proc item*(anchor: LayoutYAxisAnchor): View =
  anchor.xItem

proc item*(anchor: LayoutDimensionAnchor): View =
  anchor.xItem

proc attribute*(anchor: LayoutXAxisAnchor): LayoutAttribute =
  anchor.xAttribute

proc attribute*(anchor: LayoutYAxisAnchor): LayoutAttribute =
  anchor.xAttribute

proc attribute*(anchor: LayoutDimensionAnchor): LayoutAttribute =
  anchor.xAttribute

proc offset*(anchor: LayoutXAxisAnchor): float32 =
  anchor.xOffset

proc offset*(anchor: LayoutYAxisAnchor): float32 =
  anchor.xOffset

proc offset*(anchor: LayoutDimensionAnchor): float32 =
  anchor.xOffset

proc owningView*(guide: LayoutGuide): View =
  guide.xOwningView

proc insets*(guide: LayoutGuide): EdgeInsets =
  guide.xInsets

proc initLayoutGuide*(owningView: View, insets = insets(0.0)): LayoutGuide =
  LayoutGuide(xOwningView: owningView, xInsets: insets)

proc contentLayoutGuide*(view: View, insets = insets(0.0)): LayoutGuide =
  initLayoutGuide(view, insets)

proc initXAxisAnchor(
    item: View, attribute: LayoutAttribute, offset = 0.0'f32
): LayoutXAxisAnchor =
  LayoutXAxisAnchor(xItem: item, xAttribute: attribute, xOffset: offset)

proc initYAxisAnchor(
    item: View, attribute: LayoutAttribute, offset = 0.0'f32
): LayoutYAxisAnchor =
  LayoutYAxisAnchor(xItem: item, xAttribute: attribute, xOffset: offset)

proc initDimensionAnchor(
    item: View, attribute: LayoutAttribute, offset = 0.0'f32
): LayoutDimensionAnchor =
  LayoutDimensionAnchor(xItem: item, xAttribute: attribute, xOffset: offset)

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
  let offset =
    case anchor
    of atLeft, atLeading:
      guide.xInsets.left
    of atRight, atTrailing:
      -guide.xInsets.right
    of atTop:
      guide.xInsets.top
    of atBottom:
      -guide.xInsets.bottom
    of atCenterX:
      (guide.xInsets.left - guide.xInsets.right) / 2.0
    of atCenterY:
      (guide.xInsets.top - guide.xInsets.bottom) / 2.0
    of atWidth:
      -guide.xInsets.horizontal
    of atHeight:
      -guide.xInsets.vertical
    else:
      0.0'f32
  when anchor in ViewXAxisAnchors:
    return initXAxisAnchor(guide.xOwningView, anchor, offset)
  elif anchor in ViewYAxisAnchors:
    return initYAxisAnchor(guide.xOwningView, anchor, offset)
  elif anchor in {atWidth, atHeight}:
    return initDimensionAnchor(guide.xOwningView, anchor, offset)
  else:
    {.
      error:
        "Invalid LayoutAttribute in guide[] indexing; use one of atLeft, atRight, atLeading, atTrailing, atTop, atBottom, atCenterX, atCenterY, atWidth, atHeight."
    .}

proc `+`*(anchor: LayoutXAxisAnchor, constant: float32): LayoutXAxisAnchor =
  initXAxisAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset + constant)

proc `+`*(anchor: LayoutXAxisAnchor, constant: LayoutLength): LayoutXAxisAnchor =
  anchor + constant.resolveLayoutLength()

proc `+`*(constant: float32, anchor: LayoutXAxisAnchor): LayoutXAxisAnchor =
  anchor + constant

proc `+`*(constant: LayoutLength, anchor: LayoutXAxisAnchor): LayoutXAxisAnchor =
  anchor + constant

proc `-`*(anchor: LayoutXAxisAnchor, constant: float32): LayoutXAxisAnchor =
  initXAxisAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset - constant)

proc `-`*(anchor: LayoutXAxisAnchor, constant: LayoutLength): LayoutXAxisAnchor =
  anchor - constant.resolveLayoutLength()

proc `+`*(anchor: LayoutYAxisAnchor, constant: float32): LayoutYAxisAnchor =
  initYAxisAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset + constant)

proc `+`*(anchor: LayoutYAxisAnchor, constant: LayoutLength): LayoutYAxisAnchor =
  anchor + constant.resolveLayoutLength()

proc `+`*(constant: float32, anchor: LayoutYAxisAnchor): LayoutYAxisAnchor =
  anchor + constant

proc `+`*(constant: LayoutLength, anchor: LayoutYAxisAnchor): LayoutYAxisAnchor =
  anchor + constant

proc `-`*(anchor: LayoutYAxisAnchor, constant: float32): LayoutYAxisAnchor =
  initYAxisAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset - constant)

proc `-`*(anchor: LayoutYAxisAnchor, constant: LayoutLength): LayoutYAxisAnchor =
  anchor - constant.resolveLayoutLength()

proc `+`*(anchor: LayoutDimensionAnchor, constant: float32): LayoutDimensionAnchor =
  initDimensionAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset + constant)

proc `+`*(
    anchor: LayoutDimensionAnchor, constant: LayoutLength
): LayoutDimensionAnchor =
  anchor + constant.resolveLayoutLength()

proc `+`*(constant: float32, anchor: LayoutDimensionAnchor): LayoutDimensionAnchor =
  anchor + constant

proc `+`*(
    constant: LayoutLength, anchor: LayoutDimensionAnchor
): LayoutDimensionAnchor =
  anchor + constant

proc `-`*(anchor: LayoutDimensionAnchor, constant: float32): LayoutDimensionAnchor =
  initDimensionAnchor(anchor.xItem, anchor.xAttribute, anchor.xOffset - constant)

proc `-`*(
    anchor: LayoutDimensionAnchor, constant: LayoutLength
): LayoutDimensionAnchor =
  anchor - constant.resolveLayoutLength()

proc newLayoutConstraint*(
    firstItem: View,
    firstAttribute: LayoutAttribute,
    relation = lrEqual,
    secondItem: View = nil,
    secondAttribute = atNotAnAttribute,
    multiplier = 1.0'f32,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  result = LayoutConstraint(
    xFirstAttribute: firstAttribute,
    xRelation: relation,
    xSecondAttribute: if secondItem.isNil: atNotAnAttribute else: secondAttribute,
    xMultiplier: multiplier,
    xConstant: constant,
    xPriority: priority,
  )
  result.xFirstItemRef.target = firstItem
  result.xSecondItemRef.target = secondItem

func resolvedAnchorConstant(firstOffset, secondOffset, constant: float32): float32 =
  secondOffset + constant - firstOffset

proc newAnchorConstraint(
    firstItem: View,
    firstAttribute: LayoutAttribute,
    relation: LayoutRelation,
    secondItem: View,
    secondAttribute: LayoutAttribute,
    multiplier: float32,
    constant: float32,
    priority: LayoutPriority,
): LayoutConstraint =
  newLayoutConstraint(
    firstItem,
    firstAttribute,
    relation,
    secondItem,
    secondAttribute,
    multiplier = multiplier,
    constant = constant,
    priority = priority,
  )

proc constraintWithAnchor(
    first: LayoutXAxisAnchor,
    relation: LayoutRelation,
    second: LayoutXAxisAnchor,
    constant: float32,
    priority: LayoutPriority,
): LayoutConstraint =
  newAnchorConstraint(
    first.xItem,
    first.xAttribute,
    relation,
    second.xItem,
    second.xAttribute,
    1.0'f32,
    resolvedAnchorConstant(first.xOffset, second.xOffset, constant),
    priority,
  )

proc constraintWithAnchor(
    first: LayoutYAxisAnchor,
    relation: LayoutRelation,
    second: LayoutYAxisAnchor,
    constant: float32,
    priority: LayoutPriority,
): LayoutConstraint =
  newAnchorConstraint(
    first.xItem,
    first.xAttribute,
    relation,
    second.xItem,
    second.xAttribute,
    1.0'f32,
    resolvedAnchorConstant(first.xOffset, second.xOffset, constant),
    priority,
  )

proc constraintWithAnchor(
    first: LayoutDimensionAnchor,
    relation: LayoutRelation,
    second: LayoutDimensionAnchor,
    multiplier: float32,
    constant: float32,
    priority: LayoutPriority,
): LayoutConstraint =
  newAnchorConstraint(
    first.xItem,
    first.xAttribute,
    relation,
    second.xItem,
    second.xAttribute,
    multiplier,
    resolvedAnchorConstant(first.xOffset, second.xOffset * multiplier, constant),
    priority,
  )

proc constraintWithConstant(
    first: LayoutDimensionAnchor,
    relation: LayoutRelation,
    constant: float32,
    priority: LayoutPriority,
): LayoutConstraint =
  newAnchorConstraint(
    first.xItem,
    first.xAttribute,
    relation,
    nil,
    atNotAnAttribute,
    1.0'f32,
    constant - first.xOffset,
    priority,
  )

proc equalTo*(
    first: LayoutXAxisAnchor,
    second: LayoutXAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrEqual, second, constant, priority)

proc greaterThanOrEqualTo*(
    first: LayoutXAxisAnchor,
    second: LayoutXAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrGreaterThanOrEqual, second, constant, priority)

proc lessThanOrEqualTo*(
    first: LayoutXAxisAnchor,
    second: LayoutXAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrLessThanOrEqual, second, constant, priority)

proc equalTo*(
    first: LayoutYAxisAnchor,
    second: LayoutYAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrEqual, second, constant, priority)

proc greaterThanOrEqualTo*(
    first: LayoutYAxisAnchor,
    second: LayoutYAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrGreaterThanOrEqual, second, constant, priority)

proc lessThanOrEqualTo*(
    first: LayoutYAxisAnchor,
    second: LayoutYAxisAnchor,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrLessThanOrEqual, second, constant, priority)

proc equalTo*(
    first: LayoutDimensionAnchor,
    second: LayoutDimensionAnchor,
    multiplier = 1.0'f32,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrEqual, second, multiplier, constant, priority)

proc greaterThanOrEqualTo*(
    first: LayoutDimensionAnchor,
    second: LayoutDimensionAnchor,
    multiplier = 1.0'f32,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(
    lrGreaterThanOrEqual, second, multiplier, constant, priority
  )

proc lessThanOrEqualTo*(
    first: LayoutDimensionAnchor,
    second: LayoutDimensionAnchor,
    multiplier = 1.0'f32,
    constant = 0.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  first.constraintWithAnchor(lrLessThanOrEqual, second, multiplier, constant, priority)

proc equalTo*(
    first: LayoutDimensionAnchor, constant: float32, priority = LayoutPriorityRequired
): LayoutConstraint =
  first.constraintWithConstant(lrEqual, constant, priority)

proc initConstraintExpression(
    A: typedesc,
    firstItem: View,
    firstAttribute: LayoutAttribute,
    relation: LayoutRelation,
    secondItem: View,
    secondAttribute: LayoutAttribute,
    firstOffset: float32,
    secondOffset: float32,
    constant: float32,
): LayoutConstraintExpression[A] =
  LayoutConstraintExpression[A](
    xFirstItem: firstItem,
    xFirstAttribute: firstAttribute,
    xRelation: relation,
    xSecondItem: secondItem,
    xSecondAttribute: secondAttribute,
    xFirstOffset: firstOffset,
    xSecondOffset: secondOffset,
    xConstant: constant,
  )

proc constraintExpression(
    first: LayoutXAxisAnchor, relation: LayoutRelation, second: LayoutXAxisAnchor
): LayoutConstraintExpression[LayoutXAxisAnchor] =
  initConstraintExpression(
    LayoutXAxisAnchor, first.xItem, first.xAttribute, relation, second.xItem,
    second.xAttribute, first.xOffset, second.xOffset, 0.0'f32,
  )

proc constraintExpression(
    first: LayoutYAxisAnchor, relation: LayoutRelation, second: LayoutYAxisAnchor
): LayoutConstraintExpression[LayoutYAxisAnchor] =
  initConstraintExpression(
    LayoutYAxisAnchor, first.xItem, first.xAttribute, relation, second.xItem,
    second.xAttribute, first.xOffset, second.xOffset, 0.0'f32,
  )

proc constraintExpression(
    first: LayoutDimensionAnchor,
    relation: LayoutRelation,
    second: LayoutDimensionAnchor,
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  initConstraintExpression(
    LayoutDimensionAnchor, first.xItem, first.xAttribute, relation, second.xItem,
    second.xAttribute, first.xOffset, second.xOffset, 0.0'f32,
  )

proc constraintExpression(
    first: LayoutDimensionAnchor, relation: LayoutRelation, constant: float32
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  initConstraintExpression(
    LayoutDimensionAnchor, first.xItem, first.xAttribute, relation, nil,
    atNotAnAttribute, first.xOffset, 0.0'f32, constant,
  )

proc constraintExpression(
    first: LayoutDimensionAnchor, relation: LayoutRelation, constant: LayoutLength
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(relation, constant.resolveLayoutLength())

# These operators build expressions rather than bools. Nim's automatic >=
# rewrite would swap the anchors or reject a dimension and constant pair.
when (NimMajor, NimMinor) >= (2, 4):
  {.push warning[InvalidCmpOp]: off.}

proc `==`*(
    first, second: LayoutXAxisAnchor
): LayoutConstraintExpression[LayoutXAxisAnchor] =
  first.constraintExpression(lrEqual, second)

proc `>=`*(
    first, second: LayoutXAxisAnchor
): LayoutConstraintExpression[LayoutXAxisAnchor] =
  first.constraintExpression(lrGreaterThanOrEqual, second)

proc `<=`*(
    first, second: LayoutXAxisAnchor
): LayoutConstraintExpression[LayoutXAxisAnchor] =
  first.constraintExpression(lrLessThanOrEqual, second)

proc `==`*(
    first, second: LayoutYAxisAnchor
): LayoutConstraintExpression[LayoutYAxisAnchor] =
  first.constraintExpression(lrEqual, second)

proc `>=`*(
    first, second: LayoutYAxisAnchor
): LayoutConstraintExpression[LayoutYAxisAnchor] =
  first.constraintExpression(lrGreaterThanOrEqual, second)

proc `<=`*(
    first, second: LayoutYAxisAnchor
): LayoutConstraintExpression[LayoutYAxisAnchor] =
  first.constraintExpression(lrLessThanOrEqual, second)

proc `==`*(
    first, second: LayoutDimensionAnchor
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrEqual, second)

proc `>=`*(
    first, second: LayoutDimensionAnchor
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrGreaterThanOrEqual, second)

proc `<=`*(
    first, second: LayoutDimensionAnchor
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrLessThanOrEqual, second)

proc `==`*(
    first: LayoutDimensionAnchor, constant: float32
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrEqual, constant)

proc `==`*(
    first: LayoutDimensionAnchor, constant: LayoutLength
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrEqual, constant)

proc `>=`*(
    first: LayoutDimensionAnchor, constant: float32
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrGreaterThanOrEqual, constant)

proc `>=`*(
    first: LayoutDimensionAnchor, constant: LayoutLength
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrGreaterThanOrEqual, constant)

proc `<=`*(
    first: LayoutDimensionAnchor, constant: float32
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrLessThanOrEqual, constant)

proc `<=`*(
    first: LayoutDimensionAnchor, constant: LayoutLength
): LayoutConstraintExpression[LayoutDimensionAnchor] =
  first.constraintExpression(lrLessThanOrEqual, constant)

when (NimMajor, NimMinor) >= (2, 4):
  {.pop.}

proc constraintFromExpression(
    expression: LayoutConstraintExpression,
    multiplier = 1.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  let resolvedConstant =
    if expression.xSecondItem.isNil:
      expression.xConstant - expression.xFirstOffset
    else:
      resolvedAnchorConstant(
        expression.xFirstOffset,
        expression.xSecondOffset * multiplier,
        expression.xConstant,
      )
  newAnchorConstraint(
    expression.xFirstItem, expression.xFirstAttribute, expression.xRelation,
    expression.xSecondItem, expression.xSecondAttribute, multiplier, resolvedConstant,
    priority,
  )

proc cx*(
    expression: LayoutConstraintExpression[LayoutXAxisAnchor],
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  expression.constraintFromExpression(priority = priority)

proc cx*(
    expression: LayoutConstraintExpression[LayoutYAxisAnchor],
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  expression.constraintFromExpression(priority = priority)

proc cx*(
    expression: LayoutConstraintExpression[LayoutDimensionAnchor],
    multiplier = 1.0'f32,
    priority = LayoutPriorityRequired,
): LayoutConstraint =
  expression.constraintFromExpression(multiplier = multiplier, priority = priority)

proc cx*(constraint: LayoutConstraint): LayoutConstraint =
  constraint

proc greaterThanOrEqualTo*(
    first: LayoutDimensionAnchor, constant: float32, priority = LayoutPriorityRequired
): LayoutConstraint =
  first.constraintWithConstant(lrGreaterThanOrEqual, constant, priority)

proc lessThanOrEqualTo*(
    first: LayoutDimensionAnchor, constant: float32, priority = LayoutPriorityRequired
): LayoutConstraint =
  first.constraintWithConstant(lrLessThanOrEqual, constant, priority)
