## Native geometry for programmatic Wayland resizes.

import std/importutils
import pkg/vmath
import siwin/platforms/any/window
import siwin/platforms/wayland/[libdecor, window as wayland]

proc commitWaylandFrameSize(window: Window, size: IVec2) =
  privateAccess WindowWayland
  if not (window of WindowWayland) or not window.opened() or not window.visible() or
      window.fullscreen() or window.maximized():
    return
  let native = WindowWayland(window)
  let frame = native.libdecorFrame
  if native.kind != WindowWaylandKind.XdgSurface or native.releasing or
      not native.initialConfigureReceived or frame.isNil or
      window.size() == native.bufferSize(size):
    return

  # Siwin commits libdecor state in its configure callback. A client resize
  # instead needs to update the decorations before presenting its new buffer.
  let state = libdecor_state_new(size.x.cint, size.y.cint)
  if not state.isNil:
    libdecor_frame_commit(frame, state, nil)
    libdecor_state_free(state)

proc resizeNativeWindow*(window: Window, size: IVec2) =
  commitWaylandFrameSize(window, size)
  window.size = size
