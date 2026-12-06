# Merenda configuration

Set defaults shared by Merenda apps in `merenda/config.json` under your
platform's configuration directory. On Linux and FreeBSD this is usually
`~/.config/merenda/config.json`. Set `MERENDA_CONFIG` to load a different file.
Restart the app after editing the file.

## Theme

Choose a built-in Merenda theme by name.

```json
{"theme": "aqua"}
```

`NIMKIT_THEME` overrides the file for that process. An absent, empty, or unknown
theme name uses the default theme. Kosmo's app-specific `merendaTheme` setting
takes priority when set in its own config file.

See [CSS theming](css-theming.md) for customizing a theme.

## Popup presentation

If native menus open invisibly on a Linux compositor, draw popups inline by
setting this preference in the global configuration file.

```json
{"popupPresentation": "inline"}
```

`"window"` prefers native popup windows and falls back to inline when the
window backend has no popup support. `"automatic"` or an absent setting uses
the usual fallback, including the legacy `-d:nimkitInlinePopups` build default.
Set `NIMKIT_POPUP_PRESENTATION` to override the file for a process. Explicit
popup preferences on controls and windows take priority.
