# NimKit on iPhone and iPad

The [Tally example](../examples/ios/tally.nim) uses a text field, a count and
two buttons. It shares the usual NimKit view, constraint and action APIs with
desktop apps. The first iOS target supports one UIKit scene and one window on
iOS 15 or later.

## Run in Simulator

Use a Mac with Nim 2.2.12 or newer, Atlas, full Xcode and an installed iOS
Simulator runtime. From the repository root, run

```sh
atlas install -tuk
tools/ios.sh
```

The script opens Simulator and selects a booted iPhone or iPad when available.
To choose another device, list the devices in Xcode and pass its identifier.

```sh
xcrun simctl list devices available
tools/ios.sh --simulator "$UDID"
tools/ios.sh --build-only
tools/ios.sh --device
```

The two build-only commands write `Merenda.app` under
`build/ios/iphonesimulator/` and `build/ios/iphoneos/` respectively. The
device build targets arm64 and needs signing and a provisioning profile
before installation. The script uses the example's
[Info.plist](../examples/ios/Info.plist) and bundles IBM Plex Sans as a
fallback. Supply your own bundle identifier and signing configuration when
packaging an app.

## Adapt an app

Pass a single-window entry point to the script, for example
`tools/ios.sh examples/quick_start.nim`. All examples built by the script
share the same Simulator bundle identifier. Installing one replaces the
previous example.

Create the content view and call `app.runWindow(window, root)` on the main
thread. UIKit owns the event loop. Siwin connects the view and Metal layer,
then drives NimKit through the display link. The window follows the size
of the scene. Lay out controls relative to the root view so they follow the
safe area, rotation and the docked keyboard. The root background extends
behind the status bar and home indicator.

The primary touch drives pointer actions. Cancelling a touch releases capture
without committing the action. An editable first responder requests the
software keyboard. Text fields support committed text, deletion and Return.
Marked-text composition is still unsupported. The system pasteboard provider
handles plain text.

The default UI face comes from UIKit. Body text follows the user's Dynamic
Type setting, including changes while the scene is active. Use
`font-size: var(--font-size)` in CSS for this behavior. An explicit font size
stays fixed. The usual `NIMKIT_FONT_SIZE` and `MERENDA_FONT_SIZE` overrides
take precedence. Layout uses points, and the Metal drawable uses the display
scale.

## Scene lifecycle

The four optional `ApplicationDelegateProtocol` methods are available to
shared NimKit code. On iOS, Siwin forwards UIKit scene transitions
automatically. Each transition also posts a notification with an application
payload.

| Delegate method | Notification | When it runs |
| --- | --- | --- |
| `appWillEnterForeground` | `nkApplicationWillEnterForeground` | Before the scene appears, including the first launch |
| `appDidBecomeActive` | `nkApplicationDidBecomeActive` | The scene can accept input again |
| `appDidResignActive` | `nkApplicationDidResignActive` | The display link pauses, including during temporary interruptions |
| `appDidEnterBackground` | `nkApplicationDidEnterBackground` | Pending Metal frames have finished and the app can save state before suspension |

Use `app.isActive` to decide when to resume interactive work and
`app.isInBackground` to distinguish a background scene from a visible,
inactive one. Keep background callbacks short. A scene can reconnect to a
new native surface while retaining the same NimKit window and controls.

Rendering runs on the main thread. Popups stay within the window. Additional
windows, nested modal loops, desktop menus and terminal sessions are outside
the current iOS scope.

## Test and inspect

To run the opt-in integration test, select an iPhone or iPad simulator and
set its identifier in the environment.

```sh
MERENDA_IOS_SIMULATOR="$UDID" nim ic -r tests/tintegrations.nim "NimKit iOS simulator::*"
```

The test builds and launches Tally, inspects its rendered frame, clicks a
button, enters text and terminates the example. For interactive inspection,
run `tools/ios.sh --dev-control --simulator "$UDID"` and use the
[development control MCP server](dev-control.md#mcp-server). The endpoint is
compiled out of ordinary builds.
