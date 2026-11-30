## Kosmo's NimKit application, editor panes, and workspace orchestration.

when not defined(features.merenda.kosmo):
  {.
    error: """
Kosmo requires the "kosmo" feature. Enable it with Atlas:

  atlas install -tuk --features:kosmo
"""
  .}

import std/[math, monotimes, options, os, strutils, times, unicode]

from figdraw import len, `[]`
from sigils/hom import findFirst, isSome

import ./readerpresentation
import ../foundation/[backrefs, urls]
import ../nimkit as nimkit
import ../services/filesystem/[filesearch, listings, workspacefiles]
import ../services/git/status as gitstatus
from ../nimkit/text/textruneutils import utf8RunesForText
when defined(merendaNimkitDynlib):
  from merenda_nimkit_abi import scheduleMainThreadWork, setFrameFromLayout
else:
  from ../foundation/mainthreadwork import scheduleMainThreadWork
  from ../nimkit/view/viewgeometry import setFrameFromLayout
import ../nimkit/core/selectors as nimkitSelectors
import
  ./[
    about, applicationassets, cliopen, config, contextpanel, filesearchpanel, filetree,
    gitdiff, githubviewer, hintsmode, inputtranslation, matterworkers, moe,
    moehighlighting, panedocuments, panekeys, quickopen, recovery, scrolling, searchbar,
    settings, shortcutpresentation, shortcuts, terminalsearch, textbackendlogging,
    viewersearch, updater,
  ]

export
  cliopen, config, contextpanel, filesearchpanel, filetree, gitdiff, githubviewer,
  hintsmode, moe, moehighlighting, panedocuments, quickopen, settings, terminalsearch
export shortcuts except nativeEditingCommand, installKosmoFieldEditorCommands
export applicationassets except configureKosmoApplicationAssets
export shortcutpresentation except focusPanelNumber

const
  KosmoTabBarHeight* = 34.0'f32
  KosmoStatusBarHeight* = 28.0'f32
  KosmoStatusIconWidth = 30.0'f32
  KosmoStatusLabelStyleId = "kosmo.status-label"
  KosmoNimdexSectionStyleId = "kosmo.nimdex.section"
  KosmoKeyModeSelectorIdentifier* = "kosmo.status.keymode"
  KosmoCommandBarLineHeightMultiplier = 1.6'f32
  KosmoRenameAlertHeight* = 240.0'f32
  QuickOpenTopInset = 96.0'f32
  QuickOpenBottomInset = 24.0'f32
  KosmoEditorStyleId* = "kosmo.editor"
  KosmoPaneIndicatorStyleId* = "kosmo.pane-indicator"
  KosmoMarkdownControlsStyleId* = "kosmo.markdown-controls"
  KosmoMarkdownControlButtonStyleClass = "kosmo-markdown-control-button"
  KosmoPreviewTabStyleClass* = "kosmo-preview"
  KosmoMarkdownDefaultFontSize* = 14.0'f32
  KosmoMarkdownPreviewCacheLimit = 3
  KosmoMarkdownMinimumFontSize* = 9.0'f32
  KosmoMarkdownMaximumFontSize* = 28.0'f32
  KosmoInactivePaneStyleClass* = "kosmo-inactive-pane"
  KosmoCursorOpacity = 0.45'f32
  KosmoPaneOutlineOpacity = 0.38'f32
  KosmoInactiveTabAccentOpacity = 0.18'f32
  KosmoInactiveTabTextOpacity = 0.72'f32
  KosmoPaneOutlineWidth = 1.0'f32
  KosmoMarkdownControlsHeight = 44.0'f32
  KosmoMarkdownFontSizeIncrement = 1.0'f32
  KosmoGridOverscanRows = 1
  KosmoMoeBottomAreaRows = 1
  KosmoTabIdentifierPrefix = "kosmo.buffer."
  KosmoHelpTabIdentifier* = "kosmo.help"
  KosmoConfigTabIdentifier* = "kosmo.config"
  KosmoOutputTabIdentifier* = "kosmo.output"
  KosmoRecoveryTabIdentifier* = "kosmo.recovery"
  KosmoTerminalIdentifierPrefix = "kosmo.terminal."
  KosmoFilesTabIdentifier* = "kosmo.sidebar.files"
  KosmoFindTabIdentifier* = "kosmo.sidebar.find"
  KosmoFilesIconSvg =
    """<svg width="24" height="24" viewBox="0 0 24 24"><path fill="#000" d="M2 5h8l2 2h10v13H2z"/></svg>"""
  KosmoFindIconSvg =
    """<svg width="24" height="24" viewBox="0 0 24 24"><circle cx="10" cy="10" r="6" fill="none" stroke="#000" stroke-width="2.4"/><path fill="#000" d="M14.2 13l7 7-1.7 1.7-7-7z"/></svg>"""
  KosmoPlayIconSvg =
    """<svg width="24" height="24" viewBox="0 0 24 24"><path fill="#000" d="M6 3l15 9L6 21z"/></svg>"""
  KosmoStopIconSvg =
    """<svg width="24" height="24" viewBox="0 0 24 24"><path fill="#000" d="M5 5h14v14H5z"/></svg>"""

# Shared type declarations remain in the facade's lexical scope so implementation
# fragments can keep private fields private and avoid artificial module cycles.
include application_types
include application_editor
include application_dock
include application_windows
