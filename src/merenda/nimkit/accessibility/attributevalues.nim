## Values exchanged through accessibility attribute queries.
from ../core/types import Rect
from ../view/viewbase import View
import ./values

type AccessibilityValue* = object
  case kind*: AccessibilityValueKind
  of avNone:
    discard
  of avString:
    stringValue*: string
  of avBool:
    boolValue*: bool
  of avInt:
    intValue*: int
  of avFloat:
    floatValue*: float32
  of avRect:
    rectValue*: Rect
  of avView:
    viewValue*: View
  of avViews:
    viewValues*: seq[View]
  of avTextRange:
    textRangeValue*: AccessibilityTextRange
  of avTextRanges:
    textRangeValues*: seq[AccessibilityTextRange]
  of avRects:
    rectValues*: seq[Rect]
  of avAttributedString:
    attributedStringValue*: AccessibilityAttributedString

func initAccessibilityValue*(): AccessibilityValue =
  AccessibilityValue(kind: avNone)

func initAccessibilityValue*(value: string): AccessibilityValue =
  AccessibilityValue(kind: avString, stringValue: value)

func initAccessibilityValue*(value: bool): AccessibilityValue =
  AccessibilityValue(kind: avBool, boolValue: value)

func initAccessibilityValue*(value: int): AccessibilityValue =
  AccessibilityValue(kind: avInt, intValue: value)

func initAccessibilityValue*(value: float32): AccessibilityValue =
  AccessibilityValue(kind: avFloat, floatValue: value)

func initAccessibilityValue*(value: Rect): AccessibilityValue =
  AccessibilityValue(kind: avRect, rectValue: value)

func initAccessibilityValue*(value: View): AccessibilityValue =
  AccessibilityValue(kind: avView, viewValue: value)

func initAccessibilityValue*(value: openArray[View]): AccessibilityValue =
  AccessibilityValue(kind: avViews, viewValues: @value)

func initAccessibilityValue*(value: AccessibilityTextRange): AccessibilityValue =
  AccessibilityValue(kind: avTextRange, textRangeValue: value)

func initAccessibilityValue*(
    value: openArray[AccessibilityTextRange]
): AccessibilityValue =
  AccessibilityValue(kind: avTextRanges, textRangeValues: @value)

func initAccessibilityValue*(value: openArray[Rect]): AccessibilityValue =
  AccessibilityValue(kind: avRects, rectValues: @value)

func initAccessibilityValue*(value: AccessibilityAttributedString): AccessibilityValue =
  AccessibilityValue(kind: avAttributedString, attributedStringValue: value)
