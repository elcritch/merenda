## UIKit services for Siwin's single Metal view. All calls run on the UI thread.
import darwin/core_graphics/cggeometry
import darwin/foundation/[nsarray, nsdictionary, nsstring, nsurl]
import darwin/objc/runtime
import darwin/quartz_core/calayer
import darwin/ui_kit/uiview
import sigils/selectors
import ../themes/stylevalues
import ./pasteboards

type
  UILayoutGuide = ptr object of NSObject
  UIEdgeInsets {.bycopy.} = object
    top, left, bottom, right: CGFloat

  UIPasteboard = ptr object of NSObject
  UIApplication = ptr object of NSObject
  UIKitPasteboardProvider = ref object of DynamicAgent

proc delegate(layer: CALayer): UIView {.objc.}
proc safeAreaInsets(view: UIView): UIEdgeInsets {.objc.}
proc keyboardLayoutGuide(view: UIView): UILayoutGuide {.objc.}
proc layoutFrame(guide: UILayoutGuide): CGRect {.objc.}

proc contentInsets*(metalLayer: pointer, pointScale: float32): EdgeInsets =
  # Siwin gives us the backing layer of its UIView. UIKit owns both objects.
  let view = cast[CALayer](metalLayer).delegate()
  if view.isNil:
    return
  let
    safe = view.safeAreaInsets()
    keyboard = view.keyboardLayoutGuide().layoutFrame()
  insets(
    safe.top.float32 * pointScale,
    safe.left.float32 * pointScale,
    max(safe.bottom, keyboard.size.height).float32 * pointScale,
    safe.right.float32 * pointScale,
  )

proc sharedApplication(t: typedesc[UIApplication]): UIApplication {.objc.}
proc canOpenURL(app: UIApplication, url: NSURL): BOOL {.objc: "canOpenURL:".}
proc openURL(
  app: UIApplication,
  url: NSURL,
  options: NSDictionary[NSString, NSObject],
  completion: pointer,
) {.objc: "openURL:options:completionHandler:".}

proc openWithSystemHandler*(target: string): bool =
  ## The synchronous workspace result reports whether UIKit accepted the URL.
  let
    app = UIApplication.sharedApplication()
    url = NSURL.URLWithString(NSString(target))
  if not url.isNil and app.canOpenURL(url):
    let options = newDictionary[NSString, NSObject]()
    defer:
      options.release()
    app.openURL(url, options, nil)
    return true

proc generalPasteboard(t: typedesc[UIPasteboard]): UIPasteboard {.objc.}
proc changeCount(board: UIPasteboard): NSInteger {.objc.}
proc hasStrings(board: UIPasteboard): BOOL {.objc.}
proc plainText(board: UIPasteboard): NSString {.objc: "string".}
proc setString(board: UIPasteboard, value: NSString) {.objc: "setString:".}
proc setItems(board: UIPasteboard, items: NSArray[NSObject]) {.objc: "setItems:".}

protocol UIKitPasteboardProtocol of PasteboardProviderProtocol:
  method pasteboardTypes(
      provider: UIKitPasteboardProvider, pasteboard: Pasteboard
  ): seq[string] =
    # Checking availability must not read another app's clipboard.
    if UIPasteboard.generalPasteboard().hasStrings():
      result.add PasteboardTypeString

  method pasteboardChangeCount(
      provider: UIKitPasteboardProvider, pasteboard: Pasteboard
  ): int =
    UIPasteboard.generalPasteboard().changeCount().int

  method stringForPasteboardType(
      provider: UIKitPasteboardProvider, request: PasteboardTypeRequest
  ): string =
    if request.kind == PasteboardTypeString:
      let value = UIPasteboard.generalPasteboard().plainText()
      if not value.isNil:
        return $value

  method setStringForPasteboardType(
      provider: UIKitPasteboardProvider, request: PasteboardStringRequest
  ): bool =
    if request.kind == PasteboardTypeString:
      UIPasteboard.generalPasteboard().setString(NSString(request.value))
      return true

  method clearPasteboardContents(
      provider: UIKitPasteboardProvider, pasteboard: Pasteboard
  ): bool =
    UIPasteboard.generalPasteboard().setItems(arrayWithObjects[NSObject]())
    true

proc installUIKitPasteboard*() =
  let provider = UIKitPasteboardProvider()
  discard provider.withProtocol(UIKitPasteboardProtocol)
  generalPasteboard().provider = provider
