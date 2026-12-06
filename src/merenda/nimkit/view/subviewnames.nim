## Shared compile-time syntax for constructing named subviews.
import std/macros

func inferredSubviewIdentifier(node: NimNode): string =
  case node.kind
  of nnkIdent:
    $node
  of nnkAccQuoted:
    node.repr
  else:
    ""

macro autoNames*(rest: varargs[untyped]): untyped =
  ## Builds named subview tuples using each simple argument's variable name.
  let viewType = bindSym"View"
  result = newTree(nnkBracket)
  for child in rest:
    result.add newTree(
      nnkTupleConstr,
      newColonExpr(ident"view", newCall(viewType, child)),
      newColonExpr(ident"name", newLit(child.inferredSubviewIdentifier())),
    )
