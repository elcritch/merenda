## Action values shared by the toolkit and code that dispatches actions.

from sigils/selectors import DynamicAgent, Selector

type
  EmptyArgs* = tuple[]

  ActionArgs* = object
    sender*: DynamicAgent

  ActionSelector* = Selector[ActionArgs, EmptyArgs]

  TryToPerformArgs* = object
    selector*: ActionSelector
    sender*: DynamicAgent
