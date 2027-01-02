## A window that draws its own title bar: no system title bar, a header bar with
## the title, a button at its start, an app menu at its end, and the window
## buttons in the desktop's layout (MERENDA_DECORATION_LAYOUT overrides it, as
## in `MERENDA_DECORATION_LAYOUT=close:maximize`).

import merenda/nimkit

import sigils/selectors

let
  app = sharedApplication()
  window = newWindow("Notes", frame = rect(140, 100, 560, 380))
  root = newView()
  bar = newHeaderBar("Notes", "3 notes")
  newNote = newButton("New note")
  menuButton = newPullDownButton("Menu", frame = rect(0, 0, 84, 30))
  appMenu = newMenu("Notes")
  status =
    newLabel("Drag the header bar to move the window; double-click it to maximize.")
  newAction = actionSelector("headerBarDemoNew")
  aboutAction = actionSelector("headerBarDemoAbout")

var count = 3

proc onNew(sender: DynamicAgent) =
  inc count
  bar.subtitle = $count & " notes"

proc onAbout(sender: DynamicAgent) =
  status.text = "A header bar drawn by the app."

# Without wsmTitled, the window has no system title bar: the header bar
# takes its place.
window.styleMask = {wsmClosable, wsmMiniaturizable, wsmResizable}

newNote.target = newActionTarget(newAction, onNew)
newNote.action = newAction
let about = newMenuItem("About Notes", aboutAction)
about.target = newActionTarget(aboutAction, onAbout)
discard appMenu.add(about)
menuButton.menu = appMenu

bar.addStartView(newNote)
bar.addEndView(menuButton)
for view in [View(bar), status]:
  view.autoresizingMaskConstraints = false
  root.addSubview(view)
bar.pinEdges(toView = root, edges = {leLeft, leTop, leRight})
status.pinEdges(
  toView = root, insets = insets(0.0, 20.0, 0.0, 20.0), edges = {leLeft, leRight}
)
activate([status[atTop].equalTo(bar[atBottom], constant = 20.0'f32)])

app.runWindow(window, root)
