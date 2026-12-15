## Shared theme destinations, independent of the settings UI.

type KosmoThemeTarget* {.pure.} = enum
  All
  Moe
  Terminal
  RichText
  Markdown
  GitDiff
  GitHub

const KosmoRichTextTargets* =
  [KosmoThemeTarget.Markdown, KosmoThemeTarget.GitDiff, KosmoThemeTarget.GitHub]

func themeTargetIncludes*(target, item: KosmoThemeTarget): bool =
  ## Whether applying a theme to target includes the individual item.
  case target
  of KosmoThemeTarget.All:
    item in {
      KosmoThemeTarget.Moe, KosmoThemeTarget.Terminal, KosmoThemeTarget.Markdown,
      KosmoThemeTarget.GitDiff, KosmoThemeTarget.GitHub,
    }
  of KosmoThemeTarget.RichText:
    item in
      {KosmoThemeTarget.Markdown, KosmoThemeTarget.GitDiff, KosmoThemeTarget.GitHub}
  else:
    item == target

type
  KosmoTextThemeOverride* = object
    appearance*, area*, theme*: string

  KosmoTextThemePreferences* = object
    ## Only explicit choices are stored. Other areas follow the bundled pairing.
    followAppearance*: bool
    overrides*: seq[KosmoTextThemeOverride]

  KosmoTextThemes* = array[KosmoThemeTarget, string]

const
  KosmoThemeItems* = [
    KosmoThemeTarget.Moe, KosmoThemeTarget.Terminal, KosmoThemeTarget.Markdown,
    KosmoThemeTarget.GitDiff, KosmoThemeTarget.GitHub,
  ]
  KosmoThemeItemNames* = ["Editor", "Terminal", "Markdown", "Git Diff", "GitHub"]

proc setDefault*(
    prefs: var KosmoTextThemePreferences,
    appearance: string,
    item: KosmoThemeTarget,
    theme: string,
) =
  for i, choice in prefs.overrides:
    if choice.appearance == appearance and choice.area == $item:
      if theme.len == 0:
        prefs.overrides.delete(i)
      else:
        prefs.overrides[i].theme = theme
      return
  if theme.len > 0:
    prefs.overrides.add KosmoTextThemeOverride(
      appearance: appearance, area: $item, theme: theme
    )

proc resetDefaults*(prefs: var KosmoTextThemePreferences, appearance: string) =
  for i in countdown(prefs.overrides.high, 0):
    if prefs.overrides[i].appearance == appearance:
      prefs.overrides.delete(i)
