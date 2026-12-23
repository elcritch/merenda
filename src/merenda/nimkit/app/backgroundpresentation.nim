## Opt-in presentation that leaves keyboard focus with the user's current app.
##
## Tests and development tools can open real windows while someone works on the
## same desktop. Setting `MERENDA_BACKGROUND=1` keeps those windows from taking
## focus. They still render and accept synthetic input.

import std/[os, strutils]

const MerendaBackgroundEnv* = "MERENDA_BACKGROUND"

proc backgroundPresentation*(): bool =
  ## Whether native windows should open without activating the application.
  getEnv(MerendaBackgroundEnv).strip().toLowerAscii() in ["1", "true", "yes", "on"]

when defined(macosx) and not defined(ios):
  import darwin/app_kit/[nsapplication, nswindow]
  import darwin/foundation/nsarray
  import darwin/objc/runtime

  const
    BackgroundApplicationClass = "MerendaBackgroundApplication"
    BelowNormalWindowLevel = -1 # AppKit's NSNormalWindowLevel is 0.

  proc windows(app: NSApplication): NSArray[NSWindow] {.objc: "windows".}
  proc setLevel(window: NSWindow, level: int) {.objc: "setLevel:".}
  proc setAlphaValue(window: NSWindow, alpha: float) {.objc: "setAlphaValue:".}
  proc setIgnoresMouseEvents(
    window: NSWindow, ignores: BOOL
  ) {.objc: "setIgnoresMouseEvents:".}

  proc hideFromUser*(window: NSWindow) =
    ## Makes a window invisible to the user without ordering it out. It still
    ## renders and keeps its place in the application's window order.
    window.setAlphaValue(0.0)
    window.setIgnoresMouseEvents(true)
    window.setLevel(BelowNormalWindowLevel)

  proc applicationSuper(self: ID): ObjcSuper =
    ## Names `NSApplication` explicitly. AppKit's key-value observing slips its own
    ## subclass under a live application, so the superclass of the object's current
    ## class can be this module's class again.
    ObjcSuper(receiver: self, superClass: getClass("NSApplication"))

  proc ignoreActivation(self: ID, cmd: SEL) {.cdecl.} =
    discard

  proc ignoreForcedActivation(self: ID, cmd: SEL, force: BOOL) {.cdecl.} =
    discard

  proc keepProhibitedPolicy(
      self: ID, cmd: SEL, policy: NSApplicationActivationPolicy
  ): BOOL {.cdecl.} =
    type SetPolicy = proc(
      super: var ObjcSuper, cmd: SEL, policy: NSApplicationActivationPolicy
    ): BOOL {.cdecl, gcsafe, raises: [].}

    var super = self.applicationSuper()
    cast[SetPolicy](objc_msgSendSuper)(
      super, cmd, NSApplicationActivationPolicyProhibited
    )

  proc hideAboutPanel(self: ID, cmd: SEL, options: ID) {.cdecl.} =
    ## AppKit owns this panel, so it bypasses the toolkit's window presentation.
    type ShowPanel =
      proc(super: var ObjcSuper, cmd: SEL, options: ID) {.cdecl, gcsafe, raises: [].}

    var super = self.applicationSuper()
    cast[ShowPanel](objc_msgSendSuper)(super, cmd, options)
    for window in cast[NSApplication](self).windows():
      window.hideFromUser()

  proc keepApplicationInBackground*() =
    ## Makes the shared AppKit application impossible to activate.
    ##
    ## The windowing library requests a regular, active application when it
    ## finishes launching. An application subclass is AppKit's own way to change
    ## that. Declining the activation calls is not enough: the window server also
    ## activates an application that shows a window while launching, unless its
    ## activation policy forbids it.
    if not getClass(BackgroundApplicationClass).isNil:
      return
    var backgroundClass: ObjcClass
    addClass BackgroundApplicationClass, "NSApplication", backgroundClass:
      addMethod "activate", ignoreActivation
      addMethod "activateIgnoringOtherApps:", ignoreForcedActivation
      addMethod "setActivationPolicy:", keepProhibitedPolicy
      addMethod "orderFrontStandardAboutPanelWithOptions:", hideAboutPanel
    # The first class asked for the shared application becomes its class.
    let application =
      objc_msgSend(cast[ID](backgroundClass), selector"sharedApplication")
    if application.getClassName() != BackgroundApplicationClass:
      # Something started AppKit earlier. The subclass adds no storage, so the
      # existing instance can adopt it.
      discard application.setClass(backgroundClass)
    cast[NSApplication](application).setActivationPolicy(
      NSApplicationActivationPolicyProhibited
    )
