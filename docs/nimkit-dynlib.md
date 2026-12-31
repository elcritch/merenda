# Using the NimKit shared library

Add the `dynlib` feature to the Merenda requirement in your project's Nimble
file and run `atlas install -tuk`:

```nim
requires "https://github.com/elcritch/merenda >= 0.40.1 [dynlib]"
```

Compile with ARC and the C allocator, which must match the shared library's ABI:

```sh
nim c --mm:arc -d:useMalloc myapp.nim
```

The shared library uses `--panics:on`. A `Defect` raised by the library
terminates the host process. Client projects choose their own panic setting
and can catch exceptions derived from `CatchableError` through the generated
Nim bindings.

The first compilation downloads the platform's matching NimKit release and its
generated bindings. It verifies the archive checksum, Merenda revision, Nim
version and active dependency revisions. If a compatible release is unavailable
or cannot be downloaded, Merenda builds the library and bindings from source.
The resulting files are reused in the Merenda dependency's `build/` directory.
Remove them to repeat preparation after changing dependencies or build flags.

Downloading requires `curl`, `tar`, `git`, and the platform's SHA-256 tool.
The source fallback requires Nim 2.4.4, `nifler`, `nifmake`, the Nim compiler
sources and your platform's native build dependencies. Source builds use
Chronos for HTTPS by default, just like the published library. Linux and BSD
require OpenSSL 3 headers and libraries. macOS loads the system LibreSSL, and
Windows uses BearSSL. Pass `-d:chronosBearSSL` to use BearSSL on any platform,
or `-d:merendaUrlAssetBackend=async` to select Nim's async backend.
Compilation reports a failure if neither a release nor a local build can be
prepared. Automatic preparation currently supports native builds.
Cross-compilation uses the explicit `-d:merenda.nimkitDynlib` mode with prepared
artifacts instead.

For deployment, ship a matching library and bindings and choose its runtime
location with `-d:nativeLibrary=<path>` when compiling the application. The
library must be available at that location when the app runs. See
[install-apps.md](install-apps.md) for Merenda's app packaging workflow.

Projects that do not request the feature continue to build NimKit from source.
For an explicit local rebuild, include `deps/merenda/src/merenda/build/tasks.nims`
in the project's `config.nims` and run `nim buildDynlib`.
