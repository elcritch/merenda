# Development control

## Runtime control with the NimKit shared library

On macOS, Linux and BSD, the standard NimKit shared library includes the
development endpoint. Call these methods on the application thread. The
default socket works with MCP discovery.

```nim
import merenda/nimkit

let app = sharedApplication()
app.startDevControl()
# Run the app or pump frames here.
app.stopDevControl()
```

You can start or stop control while the app runs. `app.run()` stops it on
exit. Set a custom socket with
`app.startDevControl(DevControlOptions(socketPath: path))`. Starting twice
raises `ValueError`. The standard library ignores the startup environment
variables below. Only enable the endpoint when you trust other processes
running as your user.

## Environment-based startup

Build with `-d:merenda.devControl` to opt into environment-based startup.
Static builds without that flag omit the listener, dispatch adapter and
capture queues.

```sh
nim ic -d:merenda.devControl examples/controls_showcase.nim
nim ic -o:deps/merenda-dev tools/merenda_dev.nim
MERENDA_DEV_CONTROL=1 ./examples/controls_showcase &
app_pid=$!
./deps/merenda-dev --pid "$app_pid" windows
./deps/merenda-dev --pid "$app_pid" screenshot --window w1 --output /tmp/showcase.png
./deps/merenda-dev --pid "$app_pid" pointer --window w1 --action click --x 80 --y 100
./deps/merenda-dev --pid "$app_pid" key --window w1 --action down --key a --modifiers command
./deps/merenda-dev --pid "$app_pid" text --window w1 --text 'Hello from automation'
./deps/merenda-dev --pid "$app_pid" theme-load --file /absolute/path/theme.css
./deps/merenda-dev --pid "$app_pid" theme-reload
./deps/merenda-dev --pid "$app_pid" accessibility --window w1
./deps/merenda-dev --pid "$app_pid" accessibility-action --window w1 --element e3 --action press
kill "$app_pid"
wait "$app_pid"
```

The application opens visible windows. The shell's `&` lets you run the client
commands while the application is running. Add `MERENDA_BACKGROUND=1` to keep
those windows from taking focus; see [Background windows](#background-windows). The control transport uses Unix
sockets on macOS, Linux, and BSD.

With environment-based startup, the server starts when the application event loop is prepared and stops when
`Application.run` exits normally. `runForFrames` also pumps control requests; users
of that API must call `app.stopDevControl()` during teardown.

## Addresses and transport

The client requires exactly one destination: `--pid PID` or `--socket PATH`.
There is no registry, current-instance selection or broadcast. The default socket
is `/tmp/merenda-dev-<uid>/<pid>.sock`. Set `MERENDA_DEV_SOCKET` to an absolute path
to enable the server at another address, then use `--socket` on the client. Its
parent directory must already exist, belong to the current user, and have no
group/other permissions (normally mode 0700). Paths must fit the native socket-path limit (currently 91 bytes with Nim on
macOS, up to 100 elsewhere); the client reports the applicable limit.

Sockets have mode 0600. An occupied address is an error; the server never removes
an existing address to start. After an abnormal exit, remove a stale socket only
after verifying the process is gone. Normal shutdown removes only the inode the
server created. Local processes running as the same user are trusted.

The server handles at most four connections and four captures at a time. Requests
are limited to 128 KiB, responses to 32 MiB, and images to eight million pixels.
Socket work is nonblocking and bounded per application frame, including partial
writes. Instrumented applications with an enabled endpoint poll at most every
20 ms; an idle production build has no polling cost. Captures have a ten-second
deadline; connections have a fifteen-second deadline, extended by output progress.
The CLI accepts `--timeout MS` (default 15000). **A timeout does not prove a
mutating command was undelivered. Clients must not automatically retry input.**

## Background windows

Set `MERENDA_BACKGROUND=1` before starting any Merenda application to open its
windows without taking keyboard focus from the application you are using. It does
not need `-d:merenda.devControl`. Merenda tracks its own key window and first
responder as usual and keeps rendering, so synthetic input and screenshots work.

- **macOS:** the application cannot be activated and has no Dock icon. Its windows
  are fully transparent, ignore the mouse and sit behind normal windows. Use
  `merenda-dev`, the MCP server or a screenshot to see and drive them.
- **Windows:** windows are visible but shown without activation.
- **X11:** windows are marked as not user-initiated through `_NET_WM_USER_TIME`.
  The window manager decides whether to honor it.
- **Wayland:** the compositor alone decides which window gets focus, so the
  setting has no effect. Run tests under a nested or headless compositor.

The shared test runners turn this on by default. Background test builds also
disable native workspace URL launches. Run the tests with
`MERENDA_BACKGROUND=0` to let their windows activate, for example to test real
keyboard focus or input methods.

## Commands and screenshot semantics

`info` reports PID, protocol version, capabilities and `background`, which is true
under `MERENDA_BACKGROUND=1`.
`windows` reports opaque IDs, titles, logical content dimensions, content scale,
visibility, native readiness, logical key-window state and modal blocking. Popup
hosts are included. IDs last for one server instance, are never reused, and do not
depend on titles or memory addresses.

`screenshot` requests a fresh rendered frame after the command is accepted. The
response contains base64 PNG bytes, pixel dimensions, scale, and the completed
render ID. `--output` writes
those bytes in the **client process**; the app accepts no output file path. Images
contain the rendered client area at backing-pixel resolution with a top-left
origin. Capture happens on the renderer's owning thread before presentation, for
both main-thread and dedicated rendering. The flag enables Vulkan readback via
this repository's `config.nims`; downstream projects using Vulkan must also set
`-d:figdraw.vulkanReadback=on` in their build configuration.

Captures exclude native titlebars, desktop contents, OS shadows, system menus,
and native backdrop/blur effects. Hidden, minimized, closed or unrealized windows
are unavailable and are never shown implicitly. A fresh frame is a rendering
barrier, not a guarantee that loaders, jobs or animations have become idle.

A modal can appear in `windows` before its native render surface is ready.
Wait for `nativeReady` before taking its screenshot. An input command that
opens a modal can stay pending until it closes. Use a second client to inspect
and operate the modal while that command is pending.

`pointer` supports `move`, `down`, `up`, `drag`, `click`, and `scroll`. Coordinates
are logical content coordinates; optional buttons are `primary`, `secondary`, or
`other`. Scroll uses `--delta-x` and `--delta-y`. `key` supports `down` and `up` with
case-insensitive NimKit key names without the `key` prefix, such as `a`, `enter`,
`arrowleft`, `backspace`, and `escape`. Modifiers are comma-separated `shift`,
`control`, `option`, and `command`. `text` commits UTF-8 text to the responder; it
does not simulate IME composition. Input follows ordinary NimKit dispatch and
rejects modal-blocked windows. Responses distinguish successful delivery from the
`handled` boolean returned by the responder.

## Accessibility tree

`accessibility --window ID` returns the window's accessibility elements as a
tree, using the same NimKit accessibility protocol that controls implement for
assistive technology. Each element has an `id`, a `role`, and when present a
`label`, `value`, `identifier`, `help`, `traits`, `actions` and `children`. Its
`frame` is `[x, y, width, height]` in the logical content coordinates that
`pointer` uses, so the center of a frame can be clicked. Views that are not
accessibility elements are skipped and their element descendants are lifted to
the nearest element ancestor; hidden and ignored views are omitted.

Element IDs such as `e3` belong to one server instance, are never reused, and
stay the same while a view remains in its window's tree. Requesting a window's
full tree forgets elements that are no longer in it. `--element ID` returns only
that element's subtree. Text fields are clipped to 1000 bytes, and a tree stops
after 2000 elements with `"truncated": true`.

`accessibility-action --window ID --element ID --action NAME` performs one of the
element's listed actions, such as `press`, `increment`, `decrement`, `showMenu`,
`expand`, `collapse` or `delete`, and reports `{"performed": bool}`. An element
that has left its window fails with `element_not_found`; an action the element
does not list fails with `action_unsupported`. Reading the tree works while a
modal session blocks the window, but actions are rejected like other input.

The tree only shows what views expose through the accessibility protocol.
Custom views that draw their own content without implementing it appear as
groups, or not at all.

## Live themes

`theme-load --file PATH` reads CSS on the app's host and applies it to the
application appearance, including existing windows that inherit it and later
windows. The CLI resolves relative paths before sending them. `theme-reload`
rereads the last successfully loaded file. Each load compiles against the original
appearance saved on the first load, so removing declarations removes their effects.
Filesystem errors and CSS diagnostics leave the current appearance and reload path
unchanged. These commands require an enabled development endpoint.

Merenda Settings also has a **Refresh theme** button below the font choice on the
Typography tab. It rereads the selected bundled theme's complete CSS inheritance
chain, including `base.css` and parent themes, and keeps the chosen fonts and size.
This button is available in regular builds. It reads the source `stylesheets/`
directory recorded at build time; set `MERENDA_THEME_CSS_DIR` to another directory
containing the bundled CSS files when developing from an installed app. The panel
shows CSS or filesystem errors without replacing the active theme.

## Sigils RPC and future adapters

The private Unix socket implements Sigils' `JsonRpcIoAgent` boundary. Sigils'
`JsonRpcAdapter` and `JsonRpcDispatcher` validate JSON-RPC 2.0 messages and dispatch
the explicitly registered typed selectors on the owning GUI thread. No extra
helper thread or TCP listener is needed. Socket I/O finishes iterating connections
before emitting requests, so nested modal event loops and shutdown callbacks can
safely poll or close the endpoint.

The transport is one compact JSON-RPC request and response per connection,
separated by newlines. `merenda.request` takes the named `DevRequest` parameters:

```json
{"jsonrpc":"2.0","id":"r1","method":"merenda.request","params":{"command":"windows"}}
{"jsonrpc":"2.0","id":"r1","result":{"version":1,"id":"","ok":true,"result":{"windows":[]}}}
```

Application failures use stable string codes inside the result, such as
`window_not_found`, `invalid_css`, or `theme_load_failed`. Invalid JSON-RPC messages,
unknown methods, and invalid selector arguments use Sigils' standard JSON-RPC
errors, including `-32601` and `-32602`.

Screenshots finish asynchronously. The first call returns an application result
containing `{"pending":"r1"}`. Retrieve it with
`merenda.result` and `{"token":"r1"}` on another connection. This returns the same
pending handle while rendering is in progress, then consumes the completed result.
Handles are bounded to four and expire after fifteen seconds. **Poll the result
handle; do not resend the original input command.** `sendDevRequest` and the CLI
perform these steps automatically within one overall timeout.

Import `merenda/nimkit/devcontrol` for the request and response types, selector
descriptors, JSON hooks, and client calls such as `devSocketPath` and
`sendDevRequest`. This client can run without a GUI.
View selectors, OS-level input and native-menu automation are deferred.

## MCP server

`tools/merenda_mcp.nim` serves the same commands to MCP clients such as Claude
Code. It speaks MCP over stdio, one JSON-RPC message per line, and calls the app
through `sendDevRequest` once development control is running.

```sh
nim ic -o:deps/merenda-mcp tools/merenda_mcp.nim
claude mcp add merenda -- "$PWD/deps/merenda-mcp"
# Or pin one app as the default target:
claude mcp add merenda -- "$PWD/deps/merenda-mcp" --pid "$app_pid"
```

Start the app with `MERENDA_DEV_CONTROL=1 MERENDA_BACKGROUND=1` to work with it
through MCP without its windows interrupting you. Claude Code loads the tools when
a session starts, so restart it after adding the server.

The server accepts `--pid`, `--socket` and `--timeout MS` with the CLI's meanings.
A target is optional at startup: each tool also takes `pid` or `socket`, which
override the default. Without either, a call fails with a message naming them.

| Tool | Command | Notes |
| --- | --- | --- |
| `merenda_apps` | none | Lists `<pid>.sock` files in `/tmp/merenda-dev-<uid>/` and whether each process is alive |
| `merenda_info` | `info` | |
| `merenda_windows` | `windows` | |
| `merenda_screenshot` | `screenshot` | Returns an `image/png` content block plus metadata; `output` writes the file instead |
| `merenda_pointer` | `pointer` | Same actions, coordinates and modifiers as the CLI |
| `merenda_key` | `key` | `action` defaults to `press`, which sends `down` then `up` |
| `merenda_text` | `text` | |
| `merenda_theme_load` | `theme-load` | Relative paths resolve in the MCP server's directory |
| `merenda_theme_reload` | `theme-reload` | |
| `merenda_accessibility` | `accessibility` | Returns a one-line-per-element outline by default; `format: "json"` returns the tree |
| `merenda_accessibility_action` | `accessibility-action` | |

The outline puts each element on one line, indented by depth:

```
window w1
- e1 textField value="Ready" {focused,editable,selectable} @20,30 240x36
- e3 button "Change" value="off" [press] {button} @20,80 100x30
```

Labels and values are JSON-quoted, `#name` is the identifier, actions are in
brackets, traits in braces, and `@x,y widthxheight` is the frame.

`merenda_apps` only reads the default socket directory; it does not contact the
apps, and apps started with `MERENDA_DEV_SOCKET` are not listed. A socket whose
process is gone stays listed with `"running": false` until removed.

The adapter validates arguments with `parseDevRequest` before sending, so invalid
input never reaches the app. App errors, transport failures and invalid arguments
return a tool result with `isError: true` and a message such as
`window_not_found: Window is unavailable: w9`. Unknown tools and malformed
JSON-RPC use standard JSON-RPC errors. The server sends each input once; as with
the CLI, a timeout or a connection closed by an exiting app may follow delivery.

Embedders can call `newMcpServer` and `handleMcpMessage` from
`merenda/nimkit/devcontrol/mcp` to serve the tools over another transport. Pass a
`send` procedure to replace the socket client, for example in tests.
