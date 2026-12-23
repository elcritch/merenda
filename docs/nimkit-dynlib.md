# Using the NimKit shared library

Projects can opt in to NimKit's shared library with Merenda's `dynlib` Atlas
feature. Add the feature to the Merenda requirement in the project's Nimble
file:

```nim
requires "https://github.com/elcritch/merenda [dynlib]"
```

Run `atlas install -tuk` from the project root. Add Merenda's build tasks to the
project's `config.nims`, adjusting the path if Atlas uses another dependency
directory:

```nim
include "deps/merenda/src/merenda/build/tasks.nims"
```

Build the library and generated bindings before compiling the application:

```sh
nim buildDynlib
nim c myapp.nim
```

The feature selects the shared bindings and the compiler settings required by
their ABI. It does not build or download the library automatically. Building
requires Nim 2.4.4, `nifler`, `nifmake`, and the Nim compiler sources, as well
as the platform's native build dependencies. Rebuild the library and bindings
when changing Merenda, its dependencies, the compiler, or relevant features and
compiler flags. Enable the same Merenda features (such as `terminal` or
`chronos`) and relevant flags for the library and the application.

The bindings normally refer to the library under the Merenda checkout's
`build/` directory. For deployment, ship a matching library and bindings and
choose its runtime location with `-d:nativeLibrary=<path>` when compiling the
application. The library must be available at that location when the app runs.
See [install-apps.md](install-apps.md) for Merenda's app packaging workflow.

Projects that do not request the feature continue to build NimKit from source.
The existing `-d:merenda.nimkitDynlib` option remains available for projects
that include the build tasks but select shared-library mode via a compiler flag.
