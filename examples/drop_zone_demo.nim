## A drop zone for files: drag files onto it, or click it. Set
## `DROP_ZONE_TARGETED=1` to see the highlight files get while over it.

import std/[os, strutils]

import merenda/nimkit

import sigils/selectors

let
  app = sharedApplication()
  window = newWindow("Drop zone", frame = rect(140, 100, 460, 300))
  root = newView()
  zone = newDropZone("Drop a manuscript here", "PDF, Word or Org, or click to choose")
  status = newLabel("Nothing dropped yet.")
  chooseAction = actionSelector("dropZoneDemoChoose")

proc onChoose(sender: DynamicAgent) =
  status.text = "Clicked: an app would open a file chooser here."

zone.targetedTitle = "Release to add this manuscript"
zone.onDrop = proc(zone: DropZone, files: seq[string]) =
  status.text = "Dropped: " & files.join(", ")
zone.target = newActionTarget(chooseAction, onChoose)
zone.action = chooseAction
zone.targeted = getEnv("DROP_ZONE_TARGETED") == "1"

for view in [View(zone), status]:
  view.autoresizingMaskConstraints = false
  root.addSubview(view)
zone.pinEdges(
  toView = root,
  insets = insets(20.0, 20.0, 0.0, 20.0),
  edges = {leLeft, leTop, leRight},
)
status.pinEdges(
  toView = root, insets = insets(0.0, 20.0, 0.0, 20.0), edges = {leLeft, leRight}
)
activate(
  [
    zone[atHeight].equalTo(180.0'f32),
    status[atTop].equalTo(zone[atBottom], constant = 16.0'f32),
  ]
)

app.runWindow(window, root)
