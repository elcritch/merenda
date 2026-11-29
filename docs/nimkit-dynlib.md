# Run demos with the NimKit shared library

Build NimKit once, then compile individual demos against its generated Nim
bindings. Each demo keeps its usual `import merenda/nimkit`. The library owns
the windows, widgets, event loop and FigDraw renderer. The demo owns its
application code and handles button actions.

From the Merenda checkout, use Nim 2.4.2 and Binny 0.5.25 or later. The
producer and its consumers must use the same Nim compiler and ABI settings.
The project config supplies ARC, `useMalloc` and goto exceptions.

```sh
atlas install -tuk
nim buildDynlib
nim c -d:merenda.nimkitDynlib -r examples/quick_start.nim
```

The same build command works for `hello`, `button_demo`, `button_counter`,
`checkbox_demo` and `radio_demo`. These demos exercise the current binding
surface for windows, stacks, labels, buttons, target/action callbacks and
edge constraints. Handle exceptions within action callbacks, which execute
in the demo when the library dispatches an action.

The build places the shared library and `merenda_nimkit_abi.nim` together in
`build/` at the root of the Merenda checkout. On macOS the library is
`build/libmerenda_nimkit.dylib`. The generated binding loads it by absolute path,
so you can start the demo from another directory. To deploy the library elsewhere,
set `-d:nativeLibrary=/path/to/library` when compiling the demo. Rebuild the
library and its bindings together after changing the producer, compiler or dependencies.

To inspect a running demo, pass `-d:merenda.devControl` when building the
**library**, then launch the demo with `MERENDA_DEV_CONTROL=1`.
See the [development control guide](dev-control.md).

## Use the task in another project

With Merenda installed through Atlas, include its tasks in your project's
`config.nims`:

```nim
include "merenda/build/tasks.nims"
```

Run `nim buildDynlib` from that project. The include also configures the
generated module path and ABI settings for `nim c -d:merenda.nimkitDynlib`.
The library and bindings live in the `build/` directory of the Merenda checkout
that Atlas resolved.

To publish the build as a package task, declare it in your project's
`.nimble` file so Atlas can discover it:

```nim
import merenda/build/dynlib

task buildDynlib, "Build the NimKit shared library and Nim bindings":
  buildNimkitDynlib()
```

Run the manifest task with `atlas-run task buildDynlib`.

## Extend the binding

Select an ordinary NimKit procedure by its declaring module and name in
[the Binny export configuration](../src/merenda/nimkit/bindings/native_dynlib.json).
List each widget reference and the base classes you want callers to use under
`opaqueTypes`. For example, listing `Button` and `View` lets a demo pass a
button directly to a procedure taking a view. Copies and upcasts retain the
same widget, and the producer supplies its concrete destructor.

[The producer](../src/merenda/nimkit/bindings/producer.nim) supplies concrete
entry points for Sigils protocol calls such as `button.title = "Save"`.
[The consumer module](../src/merenda/nimkit/bindings/dynlib.nim) supplies Nim
default arguments for the generated procedures.
