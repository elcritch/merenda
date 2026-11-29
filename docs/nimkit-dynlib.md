# Run demos with the NimKit shared library

Build NimKit once, then compile individual demos against its generated Nim
bindings. The library owns the windows, widgets, DirectView composition state,
event loop and FigDraw renderer. The demo owns its application code and handles
button actions.

From the Merenda checkout, use Nim 2.4.2 and Binny 0.9.0 or later. The
producer and its consumers must use the same Nim compiler and ABI settings.
Build the library and compile its consumers with the C backend (`nim c`).
The project config supplies ARC, `useMalloc` and goto exceptions.

```sh
atlas install -tuk
nim buildDynlib
nim c -d:merenda.nimkitDynlib -r examples/button_demo.nim
```

The same build command works for `quick_start`, `hello`, `button_counter`,
`checkbox_demo` and `radio_demo`. These demos exercise the current binding
surface for windows, stacks, labels, buttons, target/action callbacks and
edge constraints. Handle exceptions within action callbacks, which execute
in the demo when the library dispatches an action.

The build places the shared library and `merenda_nimkit_abi.nim` together in
`build/` at the root of the Merenda checkout. The generated per-module bindings live
in `build/merenda/nimkit/bindings/`. On macOS the library is
`build/libmerenda_nimkit.dylib`. The generated binding loads it by absolute path,
so you can start the demo from another directory. To deploy the library elsewhere,
set `-d:nativeLibrary=/path/to/library` when compiling the demo. Rebuild the
library and its bindings together after changing the producer, compiler or dependencies.

To inspect a running demo, pass `-d:merenda.devControl` when building the
**library**, then launch the demo with `MERENDA_DEV_CONTROL=1`.
See the [development control guide](dev-control.md).

## Import NimKit modules

Use the same imports for native and dynlib builds. The public modules share
the generated widget types, so a button created through `controls` can be added
to a stack created through `containers`.

```nim
import merenda/nimkit/[containers, controls, text]

let stack = newStackView()
stack.addArrangedSubview(newLabel("Ready"), newButton("Continue"))
```

DirectViews is a separate import. The `viewBody` macro expands in the consumer.
Widget creation, keyed reuse and layout run in the shared library.

```nim
import merenda/nimkit
import merenda/nimkit/directviews

let content = newDirectView()
content.viewBody:
  HStack:
    Label("Ready")
    Button("Continue")

sharedApplication().runWindow(newWindow("Example"), content)
```

The build generates a binding for each public NimKit module. Use the public
import paths, such as `merenda/nimkit/accessibility` for accessibility queries
and notifications or `merenda/nimkit/tables` for table operations. Each module
exposes the types and routines selected for the shared library.

### Subclass a shared NimKit type

Consumers can derive from `Responder`, `View`, `CanvasView`, `StackView`, `Document`,
`ViewController`, `WindowController` and `DocumentController`. Initialize the
base through its usual NimKit initializer. A native owner can retain the
object and return it with its original runtime type and managed fields.

```nim
import merenda/nimkit/view

type Panel = ref object of View
  title: string

let parent = newView()
block:
  let panel = Panel(title: "Inspector")
  panel.initViewFields()
  parent.addSubview(panel)

let child = parent.subviews()[0]
doAssert child of Panel
doAssert Panel(child).title == "Inspector"
```

For an opaque widget, `child of Button` checks its native runtime type and
`toOpaque(child, Button)` returns the checked handle. Build the library and
client with matching Nim and ARC settings and the same shared declaration
module. Binny checks the base payload size, alignment and runtime type
identity when the library loads.

Implement NimKit protocols on a subclass as in a native build. For example,
the native view controller can call a consumer's `ViewControllerLoading.makeView`
implementation when it first needs the view. Sigils protocols use the object's
attached implementation. For ordinary Nim `method` overrides called by the
library, share the method declarations and build both sides with
`--experimental:vtables`.

The signal-driven text editor uses a consumer-defined `Responder` controller
to update a native text field. [Editor example](../examples/direct_text_binding/direct_text_binding_signal_demo.nim)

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
For bases that apps subclass, use `typeImports` with the original declaration
module and `"subclassable": true`. Binny imports public descendants declared
in that module. For a descendant declared elsewhere, use `typeImports` for
the original type or `opaqueTypes` for a handle. For example, `View` is shared
and `Button` is opaque. Upcasting a button to a view retains the same widget,
including its native destructor. Consumer-defined subclasses need no entry.

The top-level NimKit modules select the implementation for each import. For
example, `merenda/nimkit/app` exposes the shared animation types and either the
native application code or Binny’s generated procedures. The export configuration
can select a single overload by its parameter types. Binny reads defaults from
the selected Nim declarations and uses `defaultImports` for client-side helpers.

With the optional `sigils[binny]` feature, each binding exposes the protocol
contracts its public Nim module exports. Re-exporting a protocol from two modules
gives consumers the same contract through either import. For example, an app can
import `TextFieldEvents` through `merenda/nimkit/text` and connect to a native
text field's signals. Use `exportProtocolImplementation` with a native factory
to expose a named implementation. If a facade needs to omit a public contract
from the dynlib, add an `excludeDeclarations` entry with its `name` and
`bindingModule` in the Binny configuration.
