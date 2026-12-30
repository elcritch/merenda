import std/[os, json, jsonutils]

import loadline/elevate

const
  intervals* = [100, 250, 500, 1000, 2000, 5000]
  themeNames* = ["system", "macos", "macos-dark"]
  themeLabels* = ["System", "Light", "Dark"]

type Preferences* = object
  interval*, theme*: int
  fahrenheit*, commands*, ports*, smoothed*: bool
  animate*: bool = true

proc settingsPath(): string =
  let base =
    (if settingsHome().len > 0: settingsHome() / ".config"
    else: getConfigDir())
  base / "Merenda" / "loadline.json"

proc preferences*(): Preferences =
  try:
    var saved: Preferences
    withSettingsRights:
      saved =
        parseFile(settingsPath()).jsonTo(Preferences, Joptions(allowMissingKeys: true))
    if saved.interval in intervals and saved.theme in 0 .. themeNames.high:
      return saved
  except CatchableError:
    discard
  result.interval = 1000
  result.theme = 1

proc save*(settings: Preferences) =
  let path = settingsPath()
  withSettingsRights:
    createDir(path.parentDir)
    writeFile(path, $settings.toJson)
