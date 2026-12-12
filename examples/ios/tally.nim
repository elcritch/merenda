## Run on an iPhone or iPad simulator with tools/ios.sh.
import merenda/nimkit
import sigils/selectors

let
  app = sharedApplication()
  window = newWindow("Tally", frame = rect(0, 0, 390, 600))
  root = newView()
  layout = newStackView(laVertical)
  name = newTextField()
  total = newTitleLabel("0")
  actions = newStackView(laHorizontal)
  reset = newButton("Reset")
  add = newButton("Add")
  changeCount = actionSelector("changeCount")

var count = 0

proc updateCount(sender: DynamicAgent) =
  if sender == reset:
    count = 0
  else:
    inc count
  total.text = $count

let target = newActionTarget(changeCount, updateCount)
for button in [reset, add]:
  button.target = target
  button.action = changeCount

const styles = staticRead("tally.css")
root.appearance = initAppearance(parseCssTheme(styles).theme)
name.placeholder = "Counter name"
name.alignment = taCenter
total.styleId = "total"
total.alignment = taCenter
add.styleId = "add"

actions.distribution = svdFillEqually
actions.alignment = svaFill
actions.spacing = 12.0
actions.addArrangedSubview(reset, add)
layout.alignment = svaFill
layout.spacing = 16.0
layout.addArrangedSubview(name, total, actions)
root.addSubview(layout)

activateConstraints:
  layout[atCenterX] == root[atCenterX]
  layout[atCenterY] == root[atCenterY]
  layout[atWidth] <= root[atWidth] - 48.0
  layout[atWidth] <= 400.0
layout[atWidth].equalTo(400.0, priority = LayoutPriorityHigh).active = true

app.runWindow(window, root)
