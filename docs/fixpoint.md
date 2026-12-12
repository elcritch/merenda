# Fixpoint

Fixpoint is Merenda's Hacker News reader. Run `nim build_apps fixpoint` and then
`nim install_apps fixpoint` from the repository root. See the [source install
guide](install-apps.md) for platform requirements and install locations.

Run these commands to build a standalone executable in the checkout.

```sh
atlas install -tuk
nim c apps/fixpoint/fixpoint.nim
```

The standalone executable embeds the mascot as its application icon. The
install task also registers it with the desktop.
