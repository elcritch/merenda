## A standalone presentation of Merenda's built-in settings panel.

import merenda/nimkit

protocol DemoSettingsObserver of MerendaSettingsEvents:
  proc settingsAppearanceChanged(app: Application, appearance: Appearance) {.slot.} =
    app.setAppearance(appearance)

  proc settingsInvertScrollingChanged(app: Application, inverted: bool) {.slot.} =
    app.invertScrolling = inverted

  proc settingsUiScaleChanged(app: Application, scale: float32) {.slot.} =
    app.uiScale = scale

  proc settingsTextRenderingChanged(
      app: Application, rendering: TextRenderingSettings
  ) {.slot.} =
    app.textRendering = rendering

let app = sharedApplication()
let settingsWindow = newMerendaSettingsWindow(
  invertScrolling = app.invertScrolling(),
  initialUiScale = app.uiScale(),
  initialDefaults = MerendaSettings(),
  initialTextRendering = app.textRendering(),
)
app.observeProtocol(settingsWindow, DemoSettingsObserver)

app.runWindow(
  settingsWindow.window, settingsWindow.contentView(), settingsWindow.firstResponder()
)
