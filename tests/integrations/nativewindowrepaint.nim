## Native window repaint regressions.
import std/[monotimes, os, times, unittest]

import figdraw/windowing/siwinshim
from siwin/platforms/any/window import eventLoopWaker, wake

import merenda/nimkit/app/application
from merenda/nimkit/app/backend import remMainThread
import merenda/nimkit/app/windows as nimkitWindows
import merenda/foundation/mainthreadwork
import merenda/nimkit/core/types
import merenda/nimkit/view/views

when defined(linux) or defined(bsd):
  import x11/x except Window
  import x11/xlib
  import siwin/platforms/x11/window as x11Window
elif defined(windows):
  import std/importutils
  import siwin/platforms/winapi/window as winapiWindow
  import siwin/platforms/winapi/winapi as nativeWinapi

  privateAccess winapiWindow.WindowWinapi
elif defined(macosx) and not defined(ios):
  from figdraw/figbackend import RendererBackendKind
  from figdraw/figrender import backendKind

proc pumpUntilClean(
    app: Application, windows: openArray[nimkitWindows.Window], minimumFrames = 1
): bool =
  let deadline = getMonoTime() + initDuration(seconds = 5)
  while getMonoTime() < deadline:
    discard app.runForFrames(1)
    var ready = true
    for window in windows:
      if not window.nativeReady or window.nativeRenderCount() < minimumFrames or
          window.needsDisplayUpdate() or window.nativeRenderRequested():
        ready = false
    if ready and mainThreadTimerDelay(getMonoTime()) == Duration.high and
        not siwinshim.sharedSiwinGlobals().pollEvents():
      return true
    sleep(1)

proc addRepaintWindow(
    app: Application, title: string, x: float32
): nimkitWindows.Window =
  result = newWindow(title, frame = rect(x, 80, 240, 140))
  result.setContentView(newView(frame = rect(0, 0, 240, 140)))
  app.addWindow(result)
  result.makeKeyAndOrderFront()

suite "NimKit native window repaint":
  setup:
    let app = newApplication("Native Repaint Test")
    app.renderExecutionMode = remMainThread
    let
      window = app.addRepaintWindow("Repaint Target", 80)
      otherWindow = app.addRepaintWindow("Unchanged Window", 360)
    defer:
      otherWindow.close()
      window.close()
    require app.pumpUntilClean([window, otherWindow])
    let
      before = window.nativeRenderCount()
      otherBefore = otherWindow.nativeRenderCount()
      nativeWindow = window.nativeWindowOrNil()
      waker = siwinshim.sharedSiwinGlobals().eventLoopWaker()
    require not nativeWindow.isNil

  test "new panels get a follow-up frame and then settle":
    let panel = newPanel("About Test", frame = rect(640, 80, 240, 140))
    defer:
      panel.close()
    panel.setContentView(newView(frame = rect(0, 0, 240, 140)))
    app.activateWindow(panel)
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while panel.nativeRenderCount() == 0 and getMonoTime() < deadline:
      discard app.runForFrames(1)
      sleep(1)
    require panel.nativeRenderCount() > 0
    check mainThreadTimerDelay(getMonoTime()) < Duration.high
    require app.pumpUntilClean([panel], minimumFrames = 2)
    let frames = panel.nativeRenderCount()
    check frames >= 2
    waker.wake()
    discard app.runForFrames(1)
    check panel.nativeRenderCount() == frames

  test "event-loop wakes drain work without repainting clean windows":
    var workDrained = false
    scheduleMainThreadWork(
      proc(): bool =
        workDrained = true
    )
    waker.wake()
    waker.wake()
    check app.runForFrames(1) == 1
    check workDrained
    check window.nativeRenderCount() == before
    check otherWindow.nativeRenderCount() == otherBefore

  test "deferred work waits for its window to render or leave the screen":
    var runs = 0
    proc recordWork(): bool =
      inc runs

    window.scheduleAfterNextRender(recordWork)
    discard drainMainThreadWork()
    check runs == 0
    require app.pumpUntilClean([window], minimumFrames = before + 1)
    discard drainMainThreadWork()
    check runs == 1
    check otherWindow.nativeRenderCount() == otherBefore

    window.scheduleAfterNextRender(recordWork)
    window.orderOut()
    discard drainMainThreadWork()
    check runs == 2

  test "queued visual changes repaint only the invalidated window":
    var workDrained = false
    scheduleMainThreadWork(
      proc(): bool =
        window.contentView.needsDisplay = true
        workDrained = true
    )
    waker.wake()
    require app.pumpUntilClean([window, otherWindow])
    check workDrained
    check window.nativeRenderCount() > before
    check otherWindow.nativeRenderCount() == otherBefore

  test "onRender repaints a clean view tree without invalidating other windows":
    nativeWindow.redraw()
    require app.pumpUntilClean([window, otherWindow])
    check window.nativeRenderCount() > before
    check otherWindow.nativeRenderCount() == otherBefore

  when defined(macosx) and not defined(ios):
    test "Metal windows render each resize before the native resize returns":
      let renderer = window.rendererOrNil()
      require not renderer.isNil
      if renderer.backendKind() != RendererBackendKind.rbMetal:
        skip()
      else:
        require nativeWindow.rendersResizeSynchronously()
        for width in [280.0'f32, 320.0'f32, 240.0'f32]:
          let frames = window.nativeRenderCount()
          window.frame = rect(80, 80, width, 140)
          check window.nativeRenderCount() > frames
          require app.pumpUntilClean([window], minimumFrames = frames + 1)
          check abs(window.frame().size.width - width) <= 1.0'f32

  when defined(linux) or defined(bsd) or defined(windows):
    test "unhandled native activity does not request a repaint":
      block nativeActivity:
        when defined(linux) or defined(bsd):
          if nativeWindow.siwinDisplayServerName() != "x11":
            skip()
            break nativeActivity
          let
            x11NativeWindow = x11Window.WindowX11(nativeWindow)
            display = cast[ptr Display](x11NativeWindow.nativeDisplayHandle())
            handle = x11NativeWindow.nativeWindowHandle().culong
          var event: XEvent
          event.xclient = XClientMessageEvent(
            theType: ClientMessage, display: display, window: handle, format: 32
          )
          require display.XSendEvent(handle, 0, NoEventMask, event.addr) != 0
          discard display.XSync(0)
        else:
          let handle = winapiWindow.WindowWinapi(nativeWindow).handle
          require nativeWinapi.PostMessage(handle, nativeWinapi.WmNull, 0, 0) != 0

        check app.runForFrames(1) == 1
        check window.nativeRenderCount() == before
        check otherWindow.nativeRenderCount() == otherBefore

    test "native damage with a wake repaints only the damaged window":
      block nativeDamage:
        when defined(linux) or defined(bsd):
          if nativeWindow.siwinDisplayServerName() != "x11":
            skip()
            break nativeDamage
          let
            x11NativeWindow = x11Window.WindowX11(nativeWindow)
            display = cast[ptr Display](x11NativeWindow.nativeDisplayHandle())
            handle = x11NativeWindow.nativeWindowHandle().culong
        else:
          let handle = winapiWindow.WindowWinapi(nativeWindow).handle

        let originalSize = nativeWindow.size()
        for wakeFirst in [true, false]:
          let rendered = window.nativeRenderCount()
          check not window.needsDisplayUpdate()
          if wakeFirst:
            waker.wake()
          when defined(linux) or defined(bsd):
            discard display.XClearArea(handle, 0, 0, 0, 0, 1)
            discard display.XSync(0)
          else:
            require nativeWinapi.InvalidateRect(handle, nil, 0) != 0
          if not wakeFirst:
            waker.wake()

          let deadline = getMonoTime() + initDuration(seconds = 5)
          while getMonoTime() < deadline and window.nativeRenderCount() <= rendered:
            discard app.runForFrames(1)
            sleep(1)
          check window.nativeRenderCount() > rendered
          check nativeWindow.size() == originalSize
          check otherWindow.nativeRenderCount() == otherBefore
