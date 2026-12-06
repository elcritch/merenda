## User configuration shared by Merenda applications.

import std/[json, os]

const MerendaConfigEnv* = "MERENDA_CONFIG"

type MerendaConfig* = object
  theme*: string ## Default theme name. Empty uses the platform theme.
  popupPresentation*: string ## Default popup presentation by name.

proc defaultMerendaConfigPath*(): string =
  getConfigDir() / "merenda" / "config.json"

proc loadMerendaConfig*(path: string): MerendaConfig =
  ## Read configuration from a JSON file using defaults for absent or invalid values.
  try:
    let node = parseFile(path)
    if node.kind == JObject:
      result.theme = node.getOrDefault("theme").getStr()
      result.popupPresentation = node.getOrDefault("popupPresentation").getStr()
  except CatchableError:
    discard

var
  cachedConfig {.threadvar.}: MerendaConfig
  cachedConfigOverride {.threadvar.}: string
  configLoaded {.threadvar.}: bool

proc merendaConfig*(): MerendaConfig =
  ## Read the global config on first use in this thread. `MERENDA_CONFIG` selects
  ## a different file when set.
  let overridePath = getEnv(MerendaConfigEnv)
  when defined(merendaTests):
    # Keep test runs independent of the user's config file.
    if overridePath.len == 0:
      return
  if not configLoaded or overridePath != cachedConfigOverride:
    let path =
      if overridePath.len > 0:
        overridePath
      else:
        defaultMerendaConfigPath()
    cachedConfig = loadMerendaConfig(path)
    cachedConfigOverride = overridePath
    configLoaded = true
  cachedConfig
