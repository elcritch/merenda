## Values shared by selector declarations and native consumers.
import std/options
from sigils/selectors import DynamicAgent, Selector
from ../../foundation/undomanagers import UndoManager
from ./events import MouseEvent, ScrollEvent, KeyEvent

type
  EmptyArgs* = tuple[]

  MouseEventArgs* = object
    event*: MouseEvent

  ScrollEventArgs* = object
    event*: ScrollEvent

  KeyEventArgs* = object
    event*: KeyEvent

  MouseHitPolicyArgs* = object
    target*: DynamicAgent
    event*: MouseEvent

  ActionArgs* = object
    sender*: DynamicAgent

  CommandArgs* = object
    sender*: DynamicAgent

  ValidRequestorArgs* = object
    sendType*: string
    returnType*: string

  ValidationArgs* = object
    item*: DynamicAgent
    action*: Selector[ActionArgs, EmptyArgs]

  TerminationReply* = enum
    trCancel
    trNow
    trLater

  MouseEventSelector* = Selector[MouseEvent, bool]
  ScrollEventSelector* = Selector[ScrollEvent, bool]
  KeyEventSelector* = Selector[KeyEvent, bool]
  ActionSelector* = Selector[ActionArgs, EmptyArgs]
  CommandSelector* = ActionSelector
  ValidationSelector* = Selector[ValidationArgs, bool]
  ScrollEventForwardingSelector* = Selector[ScrollEvent, bool]
  KeyEquivalentSelector* = Selector[KeyEvent, bool]
  ValidRequestorSelector* = Selector[ValidRequestorArgs, Option[DynamicAgent]]
  UndoManagerSelector* = Selector[EmptyArgs, Option[UndoManager]]

  TryToPerformArgs* = object
    selector*: CommandSelector
    sender*: DynamicAgent
