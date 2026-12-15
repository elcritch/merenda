# Install desktop apps from source

Run `nim install_apps` with one or more app names from the repository root.
It builds all selected apps before installing any of them for the current user.

```sh
nim install_apps fixpoint yoggy kosmo
```

Builds run `atlas install -tk` with the selected apps' features. If that fails,
they retry once with `-tuk` to fetch dependency updates.

- Use `nim install_apps kosmo --skip-atlas` to build and install with the
  dependencies and feature settings already in `deps/` and `nim.cfg`.
- Use `nim install_apps kosmo --skip-build` to install an existing build
  without running Atlas or recompiling the app.
- Use `nim build_apps kosmo` to build without installing.

Single-app shortcuts also build before installing. To reuse dependencies,
run `nim -d:skipAtlas install_kosmo`. To reuse the app, run
`nim -d:skipBuild install_kosmo`.

Pass any subset of the app names to either task. Artifacts stay in
`build/fixpoint/`, `build/yoggy/`, and `build/kosmo/`. On
macOS, each folder contains a signed `.app` bundle. On Linux and FreeBSD it
contains the executable, and on Windows it contains the `.exe`.

| Platform | Default install |
| --- | --- |
| macOS | Signed app bundle in `~/Applications` and a command symlink in `~/.local/bin` |
| Linux and FreeBSD | Executable in `~/.local/bin` and an application menu entry and icon under `$XDG_DATA_HOME` (defaults to `~/.local/share`) |
| Windows | Executable with its icon in `%LOCALAPPDATA%\Programs\Merenda\bin` and a Start menu shortcut |

Set `FIXPOINT_INSTALL_DIR`, `YOGGY_INSTALL_DIR`, or `KOSMO_INSTALL_DIR` to put the
app in a different directory. On macOS, the corresponding `*_BIN_DIR` variable
controls where the command symlink goes. On Linux, FreeBSD, and Windows,
`KOSMO_DOC_DIR` changes the location of Kosmo's font and text library notices.

Builds require your platform's native build tools. With Nim newer than 2.4.2,
Kosmo, Fixpoint and Yoggy share one NimKit build and the generated bindings in
`build/libmerenda_nimkit_bindings/`. You need `nifler`, `nifmake`, the compiler
sources and, when installing dependencies, Atlas newer than 0.16.0. Kosmo also
supports standalone builds with Nim 2.2.12 through 2.4.2.

`nim build_apps kosmo --skip-atlas` reuses the library and bindings. It builds
them if they are missing, NimKit sources changed, or Kosmo needs terminal
bindings missing from a previous build. Run `nim buildDynlib` to refresh them
after changing dependencies or compiler flags. Each app installs a copy of
the library inside its macOS bundle or beside its executable on other platforms.

To compile a shared-library Kosmo executable directly, install dependencies
with `atlas install -tuk --features:kosmo`, then build the library and app.
The generated bindings require `nim c` for subclasses of shared NimKit views.

```sh
nim buildDynlib
nim c -d:merenda.nimkitDynlib --out:build/kosmo-dynlib src/merenda/kosmo/kosmo.nim
build/kosmo-dynlib --version
```

On macOS, the tasks use the Xcode command line tools and copy the Finder icons
from `packaging/macos/`. After changing a source PNG, regenerate the Mac icons
with `bash packaging/macos/regenerate-icons.sh`.
On Linux and FreeBSD, install the system libraries used by your X11 or Wayland
desktop and graphics driver. FreeBSD builds also use the system
`libbacktrace` package. On Windows, run from a shell with MinGW-w64 GCC and
`windres` on `PATH`. Yoggy also uses `curl` to download documentation sets.

To run the installed commands by name in a terminal, add the executable or
symlink directory to your `PATH`.
