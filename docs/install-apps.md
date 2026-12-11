# Install desktop apps from source

Run the task for the app you want from the Merenda repository root. The tasks
use Atlas to resolve dependencies and install for the current user.

```sh
nim install_fixpoint
nim install_yoggy
nim install_kosmo
```

| Platform | Default install |
| --- | --- |
| macOS | Signed app bundle in `~/Applications` and a command symlink in `~/.local/bin` |
| Linux and FreeBSD | Executable in `~/.local/bin` and an application menu entry and icon under `$XDG_DATA_HOME` (defaults to `~/.local/share`) |
| Windows | Executable with its icon in `%LOCALAPPDATA%\Programs\Merenda\bin` and a Start menu shortcut |

Set `FIXPOINT_INSTALL_DIR`, `YOGGY_INSTALL_DIR`, or `KOSMO_INSTALL_DIR` to put the
app in a different directory. On macOS, the corresponding `*_BIN_DIR` variable
controls where the command symlink goes. On Linux, FreeBSD, and Windows,
`KOSMO_DOC_DIR` changes the location of Kosmo's bundled font notices.

The tasks require Nim 2.2.12 or newer, a current Atlas, and your platform's
native build tools. On macOS,
Fixpoint and Yoggy use the Xcode command line tools and either ImageMagick or
Python 3 with Pillow to build the Finder icon. Kosmo's macOS build also uses
Homebrew, Meson, Ninja, and pkg-config to package its text libraries.
On Linux and FreeBSD, install the system libraries used by your X11 or Wayland
desktop and graphics driver. FreeBSD builds also use the system
`libbacktrace` package. On Windows, run from a shell with MinGW-w64 GCC and
`windres` on `PATH`. Yoggy also uses `curl` to download documentation sets.

To run the installed commands by name in a terminal, add the executable or
symlink directory to your `PATH`.
