import std/[unicode, unittest]

import sigils/core

import figdraw
import ./fixtures/rendergeometry
import ./fixtures/widgetflows

import merenda/nimkit
import merenda/nimkit/core/types as nimkitTypes

type
  TabDelegateSpy = ref object of Responder
    allowSecond: bool
    shouldCount: int
    didCount: int
    lastItem: TabViewItem

  TabViewDemoFixture = object
    root: View
    tabView: TabView

protocol TabDelegateSpyProtocol of TabViewDelegate:
  method shouldSelectTabViewItem(
      spy: TabDelegateSpy, tabView: TabView, item: TabViewItem
  ): bool =
    discard tabView
    inc spy.shouldCount
    item.label != "Second" or spy.allowSecond

  method didSelectTabViewItem(
      spy: TabDelegateSpy, tabView: TabView, item: TabViewItem
  ) =
    discard tabView
    inc spy.didCount
    spy.lastItem = item

proc newTabDelegateSpy(): TabDelegateSpy =
  result = TabDelegateSpy()
  initResponder(result)
  discard result.withProtocol(TabDelegateSpyProtocol)

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

func screenBoxClose(node: Fig, rect: nimkitTypes.Rect): bool =
  abs(node.screenBox.x - rect.origin.x) <= 0.01'f32 and
    abs(node.screenBox.y - rect.origin.y) <= 0.01'f32 and
    abs(node.screenBox.w - rect.size.width) <= 0.01'f32 and
    abs(node.screenBox.h - rect.size.height) <= 0.01'f32

func drawsOpaquePanelFill(node: Fig, rect: nimkitTypes.Rect): bool =
  node.kind == nkRectangle and node.screenBoxClose(rect)

proc newTabViewDemoPane(): View =
  let
    stack = newStackView(laVertical)
    title = newHeadingLabel("General")
    summary = newTextField("Application preferences live in tab view items.")
    option = newCheckBox("Open recent documents on launch")
    button = newButton("Reset Warnings")

  stack.background = color(0.98, 0.98, 0.96, 0.0)
  stack.edgeInsets = insets(18.0, 20.0)
  stack.spacing = 12.0
  stack.alignment = svaFill

  summary.editable = false
  summary.selectable = false
  option.state = bsOn
  stack.addArrangedSubview(title, summary, option, button)
  stack.addFlexibleSpacer()
  View(stack)

proc newConstraintWrappedPane(content: View, edgeInsets = insets(0.0)): View =
  result = newView()
  result.addSubview(content)
  discard content.pinEdges(
    toGuide = result.contentLayoutGuide(edgeInsets),
    edges = {leLeft, leTop, leRight, leBottom},
  )

proc newTabViewDemoFixture(): TabViewDemoFixture =
  let
    root = newView()
    layout = newStackView(laVertical)
    header = newTitleLabel("Tab View Demo")
    status = newStatusLabel("Selected tab: General")
    tabView = newTabView()
    controls = newStackView(laHorizontal)
    disabledItem = newTabViewItem("Disabled", newStackView(laVertical), "disabled")

  root.background = color(0.95, 0.96, 0.98)
  layout.spacing = 12.0
  layout.alignment = svaFill
  layout.edgeInsets = insets(22.0, 24.0)

  controls.spacing = 8.0
  controls.alignment = svaCenter
  controls.distribution = svdNatural
  controls.setHuggingPriority(LayoutPriorityRequired, laVertical)
  controls.setCompressionPriority(LayoutPriorityRequired, laVertical)
  tabView.setHuggingPriority(LayoutPriorityLow, laVertical)
  tabView.setCompressionPriority(LayoutPriorityLow, laVertical)

  discard tabView.add(newTabViewItem("General", newTabViewDemoPane(), "general"))
  discard tabView.add(newTabViewItem("Editor", newTabViewDemoPane(), "editor"))
  discard tabView.add(newTabViewItem("Account", newTabViewDemoPane(), "account"))
  disabledItem.enabled = false
  discard tabView.add(disabledItem)

  controls.addArrangedSubview(
    newButton("Previous"), newButton("Next"), newCheckBox("Tabs on bottom")
  )
  controls.addFlexibleSpacer()

  layout.addArrangedSubview(header, status, tabView, controls)
  root.addSubview(layout)
  layout.pinEdges(
    toGuide = root.contentLayoutGuide(), edges = {leLeft, leTop, leRight, leBottom}
  )
  TabViewDemoFixture(root: root, tabView: tabView)

suite "nimkit tab views":
  test "compact tabs update all buttons when the bar height or focus changes":
    let
      files = newView()
      search = newView()
      tabs = newCompactTabView(
        [
          initCompactTabItem("files", "Files", SvgMtsdfResource(), files),
          initCompactTabItem("search", "Search", SvgMtsdfResource(), search),
        ]
      )
    var buttons: seq[View]
    for child in tabs.subviews():
      if child of Button:
        buttons.add child
    require buttons.len == 2

    for height in [0.0'f32, DefaultCompactTabBarHeight]:
      tabs.tabBarHeight = height
      for button in buttons:
        check button.hidden == (height == 0.0'f32)
      check not files.hidden
      check search.hidden

    tabs.selectedIndex = 1
    check tabs.selectedIndex == 1
    check files.hidden
    check not search.hidden
    tabs.selectedIndex = -1
    check tabs.selectedIndex == 1

    for focused in [true, false]:
      for button in buttons:
        button.needsDisplay = false
      tabs.focused = focused
      for button in buttons:
        check button.needsDisplay

  test "tab view items select content views through lifecycle helpers":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      firstContent = newView()
      firstView = newConstraintWrappedPane(firstContent)
      secondView = newView()
      first = newTabViewItem("First", firstView, "first")
      second = newTabViewItem("Second", secondView, "second")

    discard tabView.add(first)
    discard tabView.add(second)

    check tabView.len == 2
    check tabView[0] == first
    check tabView.selectedIndex == 0
    check tabView.selectedItem == first
    check firstView.superview == View(tabView)
    check secondView.superview.isNil

    tabView.layoutSubtreeIfNeeded()
    check firstView.frame == tabView.contentViewRect()
    check firstContent.frame == firstView.bounds
    check not tabView.needsLayout

    tabView.frame = rect(0, 0, 560, 320)
    tabView.layoutSubtreeIfNeeded()
    check firstView.frame == tabView.contentViewRect()
    check firstContent.frame == firstView.bounds
    check not tabView.needsLayout

    tabView.selectedItem = second
    check tabView.selectedIndex == 1
    check firstView.superview.isNil
    check secondView.superview == View(tabView)
    check secondView.frame == tabView.contentViewRect()

    check tabView.delete(second)
    check tabView.len == 1
    check tabView.selectedItem == first
    check firstView.superview == View(tabView)
    check secondView.superview.isNil

  test "themes choose the tab mode unless the view sets one":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 240))
      page = newView()
    discard tabView.add(newTabViewItem("Page", page, "page"))
    tabView.appearance = initAppearance(initMacOSDarkTheme())
    check tabView.tabMode == tvmInset
    tabView.appearance = initAppearance(initPunchTheme())
    check tabView.tabMode == tvmTraditional

    # Separate tabs keep the selected view clear of the tab bar.
    tabView.tabMode = tvmSeparate
    tabView.appearance = initAppearance(initMacOSDarkTheme())
    check tabView.tabMode == tvmSeparate
    tabView.layoutSubtreeIfNeeded()
    var bar: Rect
    for subview in tabView.subviews:
      if subview != page:
        bar = subview.frame
    check page.frame == tabView.contentViewRect()
    check tabView.contentRect().minY > bar.maxY

  test "tab view delegates can veto selection and observe changes":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      first = newTabViewItem("First", newView())
      second = newTabViewItem("Second", newView())
      spy = newTabDelegateSpy()

    tabView.delegate = spy
    discard tabView.add(first)
    discard tabView.add(second)

    tabView.selectedIndex = 1
    check tabView.selectedItem == first
    check spy.shouldCount == 1
    check spy.didCount == 0

    spy.allowSecond = true
    check tabView.trySelect(second)
    check tabView.selectedItem == second
    check spy.shouldCount == 2
    check spy.didCount == 1
    check spy.lastItem == second

  test "tab view mouse and keyboard selection skip disabled tabs":
    let
      tabView = newTabView(frame = rect(0, 0, 360, 180))
      first = newTabViewItem("First", newView())
      disabled = newTabViewItem("Disabled", newView())
      third = newTabViewItem("Third", newView())

    disabled.enabled = false
    discard tabView.add(first)
    discard tabView.add(disabled)
    discard tabView.add(third)

    let disabledRect = tabView.tabRect(1)
    check not tabView.clickAt(
      initPoint(disabledRect.origin.x + 6, disabledRect.origin.y + 6)
    )
    check tabView.selectedItem == first

    check tabView.keyDown(KeyEvent(key: keyArrowRight))
    check tabView.selectedItem == third

    check tabView.keyDown(KeyEvent(key: keyArrowLeft))
    check tabView.selectedItem == first

    let thirdRect = tabView.tabRect(2)
    check tabView.clickAt(initPoint(thirdRect.origin.x + 6, thirdRect.origin.y + 6))
    check tabView.selectedItem == third

  test "arrow keys in selected pane child keep focus in the pane":
    let
      window = newWindow("Tab pane focus", frame = rect(0, 0, 360, 180))
      root = newView(frame = rect(0, 0, 360, 180))
      tabView = newTabView(frame = rect(0, 0, 360, 180))
      firstPane = newStackView(laVertical)
      secondPane = newStackView(laVertical)
      firstButton = newButton("First option")
      secondButton = newButton("Second option")
      first = newTabViewItem("First", firstPane, "first")
      second = newTabViewItem("Second", secondPane, "second")

    firstPane.addArrangedSubview(firstButton)
    secondPane.addArrangedSubview(secondButton)
    discard tabView.add(first)
    discard tabView.add(second)
    root.addSubview(tabView)
    window.setContentView(root)

    check window.makeFirstResponder(tabView)
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord)
    )
    check tabView.selectedItem == second

    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check window.firstResponder == secondButton
    check secondButton.isFocused
    check secondButton.window == window

    check not window.dispatchKeyDown(
      KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord)
    )
    check tabView.selectedItem == second
    check window.firstResponder == secondButton
    check secondButton.isFocused
    check secondButton.isFocusVisible
    check secondButton.window == window

  test "moving tabs above and below the pane preserves layout and editing":
    let
      window = newWindow("Tab placement", frame = rect(0, 0, 320, 180))
      tabView = newTabView()
      pane = newView()
      field = newTextField("Draft", frame = rect(10, 25, 200, 30))
    defer:
      window.close()
    pane.addSubview(field)
    discard tabView.add(newTabViewItem("Editor", pane, "editor"))
    discard tabView.add(newTabViewItem("Preview", newView(), "preview"))
    window.setContentView(tabView)

    for frame in [rect(0, 0, 320, 180), rect(0, 0, 480, 260)]:
      window.frame = frame
      for mode in [tvmInset, tvmTraditional]:
        tabView.tabMode = mode
        for position in [tpTop, tpBottom]:
          tabView.tabPosition = position
          tabView.layoutSubtreeIfNeeded()
          let
            tab = tabView.tabRect(0)
            content = tabView.contentRect()
            bounds = tabView.bounds()
            tabCenterY = tab.minY + tab.size.height / 2
            contentCenterY = content.minY + content.size.height / 2
          check tab.minY >= bounds.minY
          check tab.maxY <= bounds.maxY
          check content.minY >= bounds.minY
          check content.maxY <= bounds.maxY
          if position == tpTop:
            check tabCenterY < contentCenterY
          else:
            check tabCenterY > contentCenterY
          require window.clickTab(tabView, "preview")
          require window.clickTab(tabView, "editor")
          let entered = "Edited with " & $position & " " & $mode & " tabs"
          require window.replaceText(field, entered)
          check field.text == entered

  test "tab view intrinsic height includes child pane content":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      pane = newStackView(laVertical)

    pane.edgeInsets = insets(18.0, 20.0)
    pane.spacing = 12.0
    pane.alignment = svaFill
    pane.addArrangedSubview(newHeadingLabel("Account"))
    pane.addArrangedSubview(newFormLabel("Display Name"))
    pane.addArrangedSubview(newTextField("Ada Lovelace"))
    pane.addArrangedSubview(newFormLabel("Email"))
    pane.addArrangedSubview(newTextField("ada@example.com"))
    pane.addArrangedSubview(newCheckBox("Sync preferences across devices"))
    pane.addArrangedSubview(newButton("Save Account"))
    discard tabView.add(newTabViewItem("Account", pane))

    let
      paneHeight = pane
        .resolvedIntrinsicContentSize()
        .resolveIntrinsicSize(initSize(0.0, 0.0)).height
      tabHeight = tabView
        .resolvedIntrinsicContentSize()
        .resolveIntrinsicSize(initSize(0.0, 0.0)).height

    check tabHeight > 120.0'f32
    tabView.frame = rect(0, 0, 320, tabHeight)
    tabView.layoutSubtreeIfNeeded()
    check pane.frame.size.height >= paneHeight - 0.01'f32

  test "stack fill available space sizes tab content in one layout call":
    let
      layout = newStackView(laVertical, frame = rect(0, 0, 320, 220))
      title = newView(frame = rect(0, 0, 100, 20))
      tabView = newTabView()
      page = newView()

    layout.spacing = 10.0
    layout.alignment = svaCenter
    layout.distribution = svdNatural
    tabView.setHuggingPriority(LayoutPriorityRequired, laVertical)
    tabView.setCompressionPriority(LayoutPriorityRequired, laVertical)
    discard tabView.add(newTabViewItem("General", page))
    layout.addArrangedSubview(title)
    layout.fillAvailableSpace(tabView)

    layout.layoutSubtreeIfNeeded()

    check title.frame() == rect(110.0, 0.0, 100.0, 20.0)
    check tabView.frame() == rect(0.0, 30.0, 320.0, 190.0)
    check page.frame() == tabView.contentViewRect()

  test "tab view fitting size includes every constraint-wrapped page":
    let
      tabView = newTabView(frame = rect(0, 0, 120, 80))
      wideStack = newStackView(laVertical)
      tallStack = newStackView(laVertical)

    wideStack.addArrangedSubview(
      newButton("A deliberately wide setting that must fit without clipping")
    )
    for label in ["First", "Second", "Third", "Fourth", "Fifth"]:
      tallStack.addArrangedSubview(newButton(label))
    tallStack.spacing = 10.0

    let
      widePage = newConstraintWrappedPane(wideStack, insets(8.0, 14.0))
      tallPage = newConstraintWrappedPane(tallStack, insets(16.0, 10.0))
      widePageSize = widePage.fittingSize()
      tallPageSize = tallPage.fittingSize()

    discard tabView.add(newTabViewItem("Wide", widePage))
    discard tabView.add(newTabViewItem("Tall", tallPage))

    let tabSize = tabView.fittingSize()
    check tabSize.width >= widePageSize.width + 32.0'f32
    check tabSize.height > tallPageSize.height

    tabView.frame = rect(initPoint(), tabSize)
    tabView.layoutSubtreeIfNeeded()
    check widePage.frame() == tabView.contentViewRect()

  test "unselected tab page changes invalidate tab fitting size":
    let
      root = newView(frame = rect(0, 0, 400, 240))
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      firstStack = newStackView(laVertical)
      secondStack = newStackView(laVertical)
      changingButton = newButton("Short")

    firstStack.addArrangedSubview(newButton("First"))
    secondStack.addArrangedSubview(changingButton)
    discard tabView.add(newTabViewItem("First", newConstraintWrappedPane(firstStack)))
    discard tabView.add(newTabViewItem("Second", newConstraintWrappedPane(secondStack)))
    root.addSubview(tabView)
    root.layoutSubtreeIfNeeded()
    root.needsLayout = false
    tabView.needsLayout = false

    let initialWidth = tabView.fittingSize().width
    changingButton.title =
      "A much longer unselected setting that changes the required panel width"

    check root.needsLayout
    check tabView.needsLayout
    check tabView.fittingSize().width > initialWidth

  test "replacing a selected tab item view updates hosted content":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      oldView = newView()
      replacement = newStackView(laVertical)
      item = newTabViewItem("General", oldView)

    replacement.addArrangedSubview(newButton("Replacement"))
    discard tabView.add(item)
    check oldView.superview() == View(tabView)

    item.view = replacement
    tabView.layoutSubtreeIfNeeded()

    check oldView.superview().isNil
    check replacement.superview() == View(tabView)
    check replacement.frame() == tabView.contentViewRect()

  test "tab view renders panel tab labels and selected content":
    let
      tabView = newTabView(frame = rect(0, 0, 320, 180))
      content = newView()
      item = newTabViewItem("General", content)

    tabView.appearance = initAppearance(initAquaTheme())
    content.background = color(0.20, 0.40, 0.80)
    discard tabView.add(item)

    let renders = buildRenders(tabView)
    var
      labelFound = false
      panelFound = false
      contentFound = false

    for node in renders[DefaultDrawLevel].resolvedNodes():
      if node.kind == nkText:
        labelFound = true
        check node.screenBox.y < tabView.contentRect.origin.y
      if node.kind == nkRectangle and node.screenBox.y == tabView.contentRect.origin.y and
          node.screenBox.w == 320.0:
        panelFound = true
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == color(0.20, 0.40, 0.80).rgba:
        contentFound = true

    check labelFound
    check panelFound
    check contentFound

  test "tab face fill comes from selected chrome":
    let
      appearance = initAppearance()
      baseFill = fill(color(0.98, 0.98, 0.96, 1.0))
      highlightFill = fill(color(0.82, 0.84, 0.88, 0.73))
      selectedAqua = appearance.chromeFill(
        chromeContext(AquaChromeName, crTab, cpFace, baseFill, {ssSelected})
      )
      highlightAqua = appearance.chromeFill(
        chromeContext(AquaChromeName, crTab, cpHighlight, highlightFill)
      )
      defaultChrome = appearance.chromeFill(
        chromeContext(DefaultChromeName, crTab, cpFace, baseFill, {ssSelected})
      )

    check selectedAqua != baseFill
    check highlightAqua == highlightFill
    check defaultChrome == baseFill

  test "selected tab only rounds the edge away from the pane":
    let tabView = newTabView(frame = rect(0, 0, 320, 180))
    tabView.tabMode = tvmTraditional
    discard tabView.add(newTabViewItem("General", newView()))

    var topTabFound = false
    for node in buildRenders(tabView)[DefaultDrawLevel].resolvedNodes():
      if node.kind == nkRectangle and node.screenBoxClose(tabView.tabRect(0)):
        topTabFound = true
        check node.corners[dcTopLeft] > 0'u16
        check node.corners[dcTopRight] > 0'u16
        check node.corners[dcBottomLeft] == 0'u16
        check node.corners[dcBottomRight] == 0'u16
    check topTabFound

    tabView.tabPosition = tpBottom
    var bottomTabFound = false
    for node in buildRenders(tabView)[DefaultDrawLevel].resolvedNodes():
      if node.kind == nkRectangle and node.screenBoxClose(tabView.tabRect(0)):
        bottomTabFound = true
        check node.corners[dcTopLeft] == 0'u16
        check node.corners[dcTopRight] == 0'u16
        check node.corners[dcBottomLeft] > 0'u16
        check node.corners[dcBottomRight] > 0'u16
    check bottomTabFound

  test "tab view selected pane does not redraw panel over resized content":
    let fixture = newTabViewDemoFixture()

    fixture.root.appearance = initAppearance(initAquaTheme())
    fixture.root.frame = rect(0, 0, 560, 500)
    let
      renders = buildRenders(fixture.root)
      panelRect = fixture.tabView.rectToWindow(fixture.tabView.contentRect())

    var
      panelFillCount = 0
      resetWarningsTextFound = false

    for node in renders[DefaultDrawLevel].resolvedNodes():
      if node.drawsOpaquePanelFill(panelRect):
        inc panelFillCount
      if node.kind == nkText and node.renderedText() == "Reset Warnings":
        resetWarningsTextFound = true

    check panelFillCount == 1
    check resetWarningsTextFound
