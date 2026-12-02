## Nim 2 side of the demo. Binny exposes the Slider as an owned Nimony handle.
import std/[compilesettings, os]
import binny/nimony_bindings
import merenda/nimkit
import sigils/selectors

proc newVolumeSlider(percent: int): Slider =
  result = newSlider(0, 100, percent.float32)
  result.stepValue = 1

proc setVolume(slider: Slider, percent: int) =
  slider.value = percent.float32

proc volume(slider: Slider): int =
  int(slider.value)

proc showVolumeSlider(slider: Slider) =
  let
    app = sharedApplication()
    window = newWindow("Nimony volume slider", frame = rect(120, 120, 360, 140))
    root = newView()
    layout = newStackView(laVertical)
    label = newTitleLabel()
    action = actionSelector("volumeChanged")

  proc updateLabel(sender: DynamicAgent) =
    label.text = "Volume " & $Slider(sender).volume & "%"

  slider.target = newActionTarget(action, updateLabel)
  slider.action = action
  updateLabel(slider)
  layout.spacing = 12
  layout.alignment = svaFill
  layout.addArrangedSubview(label, slider)
  root.addSubview(layout)
  layout.pinEdges(
    toGuide = root.contentLayoutGuide(insets(24)), edges = {leTop, leLeft, leRight}
  )
  app.runWindow(window, root, slider)

const outputDir = querySetting(SingleValueSetting.outDir)
generateNimonyBindings(
  outputDir / "nimkit_volume.nim",
  outputDir / querySetting(SingleValueSetting.outFile),
  "merendaVolume",
  newVolumeSlider,
  setVolume,
  volume,
  showVolumeSlider,
)
