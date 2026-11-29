## Client-side syntax for naming subviews and activating layout constraints.
import std/macros
from ./viewclasses import View

type NamedSubview* = tuple[view: View, name: string]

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

proc isPriorityPipe(node: NimNode): bool =
  node.kind == nnkInfix and node[0].eqIdent("|") and node[2].eqIdent("priority")

proc cxCallFromBlockStatement(statement: NimNode): NimNode =
  if statement.kind == nnkAsgn:
    let left = statement[0]
    if left.isPriorityPipe():
      return newCall(
        ident"cx", left[1], newTree(nnkExprEqExpr, ident"priority", statement[1])
      )
    if left.kind == nnkInfix and left.len == 3 and left[2].isPriorityPipe():
      var expression = copyNimTree(left)
      expression[2] = left[2][1]
      return newCall(
        ident"cx", expression, newTree(nnkExprEqExpr, ident"priority", statement[1])
      )
  newCall(ident"cx", statement)

macro activateConstraints*(constraints: varargs[untyped]): untyped =
  result = newCall(ident"activate")
  if constraints.len == 1 and constraints[0].kind == nnkStmtList:
    for statement in constraints[0]:
      if statement.kind != nnkEmpty:
        result.add statement.cxCallFromBlockStatement()
  else:
    for constraint in constraints:
      result.add constraint
