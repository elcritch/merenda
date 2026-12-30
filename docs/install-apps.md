# Install desktop apps from source

Run `nim install_apps` with one or more app names from the repository root.
It builds all selected apps before installing any of them for the current user.

```sh
nim install_apps fixpoint yoggy
```

Builds run `atlas install -tk` with the selected apps' features. If that fails,
they retry once with `-tuk` to fetch dependency updates.

- Use `nim install_apps fixpoint --skip-atlas` to build and install with the
  dependencies and feature settings already in `deps/` and `nim.cfg`.
- Use `nim install_apps fixpoint --skip-build` to install an existing build
  without running Atlas or recompiling the app.
- Use `nim build_apps fixpoint` to build without installing.

Single-app shortcuts also build before installing. To reuse dependencies,
run `nim -d:skipAtlas install_fixpoint`. To reuse the app, run
`nim -d:skipBuild install_fixpoint`.

Pass any subset of the app names to either task. Artifacts stay in
`build/fixpoint/` and `build/yoggy/`. On
macOS, each folder contains a signed `.app` bundle. On Linux and FreeBSD it
contains the executable, and on Windows it contains the `.exe`.

| Platform | Default install |
| --- | --- |
| macOS | Signed app bundle in `~/Applications` and a command symlink in `~/.local/bin` |
| Linux and FreeBSD | Executable in `~/.local/bin` and an application menu entry and icon under `$XDG_DATA_HOME` (defaults to `~/.local/share`) |
| Windows | Executable with its icon in `%LOCALAPPDATA%\Programs\Merenda\bin` and a Start menu shortcut |

Set `FIXPOINT_INSTALL_DIR` or `YOGGY_INSTALL_DIR` to put the
app in a different directory. On macOS, the corresponding `*_BIN_DIR` variable
controls where the command symlink goes.

The app tasks require Nim 2.4.4 or later and your platform's native build tools.
Fixpoint and Yoggy share one NimKit build and the generated bindings in
`build/libmerenda_nimkit_bindings/`. You need `nifler`, `nifmake`, the compiler
sources and, when installing dependencies, Atlas 0.16.1 or later. Chronos uses
the system LibreSSL on macOS and BearSSL on Windows. On other platforms it uses
OpenSSL 3, including its headers at build time and shared libraries at runtime.

`nim build_apps fixpoint --skip-atlas` reuses the library and bindings. It builds
them if they are missing or NimKit sources changed. Run `nim buildDynlib` to refresh them
after changing dependencies or compiler flags. Each app installs a copy of
the library inside its macOS bundle or beside its executable on other platforms.

With Nim 2.4.4 or later, `nim buildDynlib` uses Nim's incremental compiler,
except on Windows, where the resulting library would require Vulkan.
Rebuilds recheck and compile only changed modules. To use the normal C backend,
run `nim -d:merenda.nimkitBackend=c buildDynlib` instead. Run incremental builds
from the repository root: `nim ic` names generated C files relative to the
working directory, so a build started elsewhere recompiles every C file once.

For the Kosmo editor, see its [installation guide](https://github.com/elcritch/kosmo/blob/main/docs/releasing-kosmo.md).

On macOS, the tasks use the Xcode command line tools and copy the Finder icons
from `packaging/macos/`. After changing a source PNG, regenerate the Mac icons
with `bash packaging/macos/regenerate-icons.sh`.
On Linux and FreeBSD, install the system libraries used by your X11 or Wayland
desktop and graphics driver. FreeBSD builds also use the system
`libbacktrace` package. On Windows, run from a shell with MinGW-w64 GCC and
`windres` on `PATH`. Yoggy also uses `curl` to download documentation sets.

To run the installed commands by name in a terminal, add the executable or
symlink directory to your `PATH`.

## Debug symbols

App builds and installs omit native debug symbols by default. Pass
`-d:debugSymbols` to keep source lines and inlined frames in backtraces.
For detailed local variables and types, also pass `-d:fullDebugSymbols`.
The detail flag alone does not enable symbols.

```sh
nim -d:debugSymbols build_apps fixpoint --skip-atlas
nim -d:debugSymbols -d:fullDebugSymbols install_apps fixpoint --skip-atlas
nim c -d:debugSymbols apps/life/life.nim
```

Direct builds with `--debugger:native` also use compact symbols by default.
Clang emits line tables and GCC uses `-g1`. Linux builds compress compact
debug sections with zlib.

When symbols are enabled, macOS app tasks include the matching dSYM beside
the executable inside the signed bundle. Rebuild when changing modes because
`--skip-build` reuses the previous app. The shared NimKit library keeps its
own build settings.
