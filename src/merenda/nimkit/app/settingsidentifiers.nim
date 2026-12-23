## Identifiers for the controls and tabs in Merenda Settings.

import std/strutils

const
  SettingsThemePickerIdentifier* = "settings-theme-picker"
  SettingsUIFontButtonIdentifier* = "settings-ui-font-button"
  SettingsMonospaceFontButtonIdentifier* = "settings-monospace-font-button"
  SettingsFontPickerIdentifier* = "settings-font-picker"
  SettingsRefreshThemeIdentifier* = "settings-refresh-theme"
  SettingsResetIdentifier* = "settings-reset"
  SettingsSaveDefaultsIdentifier* = "settings-save-defaults"
  SettingsAutoSaveDefaultsIdentifier* = "settings-auto-save-defaults"
  SettingsAppearanceTabIdentifier* = "appearance"
  SettingsTypographyTabIdentifier* = "typography"
  SettingsBehaviorTabIdentifier* = "behavior"
  SettingsInvertScrollingIdentifier* = "settings-invert-scrolling"
  SettingsUiScaleIdentifier* = "settings-ui-scale-stepper"
  SettingsGlyphPositioningIdentifier* = "settings-glyph-positioning"
  SettingsTextHintingIdentifier* = "settings-text-hinting"
  SettingsLcdFilteringIdentifier* = "settings-lcd-filtering"
  SettingsTextRenderingDisplayIdentifier* = "settings-text-rendering-display"

type SettingsTheme* = enum
  stDarkBSD
  stAqua
  stMacOS
  stMacOSDark
  stMacOSAdaptive
  stPeachy
  stSynthwave83
  stPunch
  stSeafoam
  stSeafoamDark
  stWindows11
  stWindows11Dark
  stGtk4
  stGtk4Dark

func title*(theme: SettingsTheme): string =
  case theme
  of stDarkBSD: "DarkBSD"
  of stAqua: "Aqua"
  of stMacOS: "macOS"
  of stMacOSDark: "macOS Dark"
  of stMacOSAdaptive: "macOS Adaptive"
  of stPeachy: "Peachy"
  of stSynthwave83: "Synthwave '83"
  of stPunch: "Punch"
  of stSeafoam: "Seafoam"
  of stSeafoamDark: "Seafoam Dark"
  of stWindows11: "Windows 11"
  of stWindows11Dark: "Windows 11 Dark"
  of stGtk4: "GTK4"
  of stGtk4Dark: "GTK4 Dark"

func themeIdentifier*(theme: SettingsTheme): string =
  case theme
  of stDarkBSD: "darkbsd"
  of stAqua: "aqua"
  of stMacOS: "macos"
  of stMacOSDark: "macos-dark"
  of stMacOSAdaptive: "macos-adaptive"
  of stPeachy: "peachy"
  of stSynthwave83: "synthwave83"
  of stPunch: "punch"
  of stSeafoam: "seafoam"
  of stSeafoamDark: "seafoam-dark"
  of stWindows11: "windows11"
  of stWindows11Dark: "windows11-dark"
  of stGtk4: "gtk4"
  of stGtk4Dark: "gtk4-dark"

func settingsTheme*(identifier: string): SettingsTheme =
  case identifier.strip().toLowerAscii()
  of "aqua":
    stAqua
  of "macos", "mac-os", "mac", "modern-macos":
    stMacOS
  of "macos-dark", "macosdark", "mac-os-dark", "dark-macos", "modern-macos-dark":
    stMacOSDark
  of "macos-adaptive", "macosadaptive", "mac-os-adaptive", "adaptive", "adaptive-macos":
    stMacOSAdaptive
  of "peachy", "peach", "peachy83":
    stPeachy
  of "punch":
    stPunch
  of "seafoam", "seafoam-light":
    stSeafoam
  of "seafoam-dark", "dark-seafoam":
    stSeafoamDark
  of "windows11", "windows", "fluent":
    stWindows11
  of "windows11-dark", "windows-dark", "fluent-dark":
    stWindows11Dark
  of "gtk4", "gtk", "adwaita":
    stGtk4
  of "gtk4-dark", "gtk-dark", "adwaita-dark":
    stGtk4Dark
  of "synthwave83", "synthwave-83", "synthwave":
    stSynthwave83
  else:
    stDarkBSD
