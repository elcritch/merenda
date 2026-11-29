## Selector signatures for accessibility queries, actions, and text navigation.
import sigils/selectors
import ./values

when defined(merendaNimkitDynlib):
  from merenda_nimkit_abi import AccessibilityValue, Point, Rect, View
else:
  from ../core/types import Point, Rect
  from ../view/viewbase import View
  from ./attributevalues import AccessibilityValue

protocol AccessibilityProtocol:
  method accessibilityElement*(): bool {.optional.}
  method setAccessibilityElement*(value: bool) {.optional.}
  method accessibilityIgnored*(): bool {.optional.}
  method setAccessibilityIgnored*(value: bool) {.optional.}
  method accessibilityRole*(): AccessibilityRole {.optional.}
  method setAccessibilityRole*(role: AccessibilityRole) {.optional.}
  method accessibilityLabel*(): string {.optional.}
  method setAccessibilityLabel*(label: string) {.optional.}
  method accessibilityValue*(): string {.optional.}
  method setAccessibilityValue*(value: string) {.optional.}
  method accessibilityHelp*(): string {.optional.}
  method setAccessibilityHelp*(value: string) {.optional.}
  method accessibilityIdentifier*(): string {.optional.}
  method setAccessibilityIdentifier*(value: string) {.optional.}
  method accessibilityTraits*(): AccessibilityTraits {.optional.}
  method setAccessibilityTraits*(traits: AccessibilityTraits) {.optional.}
  method isAccessibilityElement*(): bool {.optional.}
  method isAccessibilityIgnored*(): bool {.optional.}
  method accessibilityFrame*(): Rect {.optional.}
  method accessibilityParent*(): View {.optional.}
  method accessibilityChildren*(): seq[View] {.optional.}
  method accessibilityAttributeNames*(): seq[string] {.optional.}
  method accessibilityAttributeValue*(
    attribute: string
  ): AccessibilityValue {.optional.}

  method accessibilityIsAttributeSettable*(attribute: string): bool {.optional.}
  method accessibilitySetAttributeValue*(
    attribute: string, value: AccessibilityValue
  ): bool {.optional.}

  method accessibilityTextLength*(): int {.optional.}
  method accessibilitySelectedTextRange*(): AccessibilityTextRange {.optional.}
  method accessibilitySelectedTextRanges*(): seq[AccessibilityTextRange] {.optional.}
  method accessibilityVisibleCharacterRange*(): AccessibilityTextRange {.optional.}
  method setAccessibilitySelectedTextRange*(
    range: AccessibilityTextRange
  ): bool {.optional.}

  method accessibilityInsertionPoint*(): int {.optional.}
  method accessibilityInsertionPointLine*(): int {.optional.}
  method setAccessibilityInsertionPoint*(index: int): bool {.optional.}
  method accessibilityAttributedStringForRange*(
    range: AccessibilityTextRange
  ): AccessibilityAttributedString {.optional.}

  method accessibilityBoundsForTextRange*(
    range: AccessibilityTextRange
  ): seq[Rect] {.optional.}

  method accessibilityBoundsForCharacter*(index: int): Rect {.optional.}
  method accessibilityCharacterIndexAtPoint*(point: Point): int {.optional.}
  method accessibilityLineRange*(line: int): AccessibilityTextRange {.optional.}
  method accessibilityLineForCharacter*(index: int): int {.optional.}
  method accessibilityBoundsForLine*(line: int): Rect {.optional.}

  method accessibilityActionNames*(): seq[string] {.optional.}
  method accessibilityActionDescription*(action: string): string {.optional.}
  method accessibilityPerformAction*(action: string): bool {.optional.}
