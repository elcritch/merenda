import merenda/nimkit
import merenda/nimkit/directviews

let
  app = sharedApplication()
  window = newWindow("Nimkit Button Demo", frame = rect(100, 100, 360, 220))
  root = newView()
  layout = newDirectView()

var status: Label

layout.spacing = 12.0
layout.alignment = svaFill
layout.viewBody:
  Label("Ready", lsStatus):
    status = this
  Button("Click"):
    this.onAction(status) do(sender: Button, label: Label):
      label.text = "Clicked"

root.addSubview(layout)
layout.pinEdges(
  toGuide = root.contentLayoutGuide(insets(24.0, 24.0, 0.0, 24.0)),
  edges = {leLeft, leTop, leRight},
)

app.runWindow(window, root)
