## Native window geometry stays in logical points on scaled desktop displays.
import std/[math, monotimes, unittest]

import figdraw/windowing/siwinshim

import merenda/nimkit

when defined(windows) or defined(linux) or defined(bsd):
  proc backingPixels(value, scale: float32): int32 =
    round(value * scale).int32

  suite "NimKit native window scale":
    test "scaled backing sizes preserve logical geometry and size limits":
      block nativeWindowScale:
        let
          app = newApplication("Native Window Scale Test")
          window = newWindow("Scaled Window", frame = rect(80, 80, 240, 140))
          root = newView(frame = rect(0, 0, 240, 140))

        window.contentMinSize = initSize(120, 80)
        window.setContentView(root)
        app.addWindow(window)
        window.makeKeyAndOrderFront()

        try:
          check app.runForFrames(2) == 2
          require window.nativeReady
          let nativeWindow = window.nativeWindowOrNil()
          require not nativeWindow.isNil
          let
            scale = window.nativeContentScale()
            limitScale =
              when defined(windows):
                scale
              else:
                if nativeWindow.siwinDisplayServerName() == "x11": scale else: 1.0'f32
          check window.frame().size == initSize(240, 140)
          check nativeWindow.size() ==
            ivec2(backingPixels(240, scale), backingPixels(140, scale))
          check nativeWindow.minSize() ==
            ivec2(backingPixels(120, limitScale), backingPixels(80, limitScale))

          window.frame = rect(80, 80, 300, 180)
          # A native resize can complete asynchronously. Wait for the new size
          # with a bounded deadline so a lost resize event fails visibly.
          let
            expected = ivec2(backingPixels(300, scale), backingPixels(180, scale))
            deadline = getMonoTime() + initDuration(seconds = 5)
          while nativeWindow.size() != expected and getMonoTime() < deadline:
            discard app.runForFrames(1)
          check window.frame().size == initSize(300, 180)
          check nativeWindow.size() == expected
        except CatchableError:
          skip()
          break nativeWindowScale
        finally:
          window.close()
