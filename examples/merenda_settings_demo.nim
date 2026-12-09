## A standalone presentation of Merenda's built-in settings panel.

import merenda/nimkit

let app = sharedApplication()
let settingsWindow = newMerendaSettingsWindow(
  proc(appearance: Appearance) =
    app.setAppearance(appearance),
  invertScrolling = app.invertScrolling(),
  invertScrollingHandler = proc(inverted: bool) =
    app.invertScrolling = inverted,
  initialUiScale = app.uiScale(),
  uiScaleHandler = proc(scale: float32) =
    app.uiScale = scale,
  initialTextRendering = app.textRendering(),
  textRenderingHandler = proc(settings: TextRenderingSettings) =
    app.textRendering = settings,
)

app.runWindow(
  settingsWindow.window, settingsWindow.contentView(), settingsWindow.firstResponder()
)
