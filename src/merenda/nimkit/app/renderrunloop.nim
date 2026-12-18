## A Core Foundation run loop that a render thread waits in, so the Metal
## display links scheduled on that thread and work published by other threads
## share one wait. Other platforms, and threads that never attach, keep
## waiting on their channels; `wake` is then a no-op.

import std/atomics
import threading/smartptrs

when defined(macosx) and not defined(ios):
  {.passL: "-framework CoreFoundation".}

  type
    CFIndex = int
    CFRunLoopSourceContext = object
      version: CFIndex
      info, retain, release, copyDescription, equal, hash, schedule, cancel, perform:
        pointer

  var
    kCFRunLoopDefaultMode {.importc.}: pointer
    kCFRunLoopCommonModes {.importc.}: pointer

  proc CFRunLoopGetCurrent(): pointer {.importc.}
  proc CFRunLoopSourceCreate(
    allocator: pointer, order: CFIndex, context: ptr CFRunLoopSourceContext
  ): pointer {.importc.}

  proc CFRunLoopAddSource(loop, source, mode: pointer) {.importc.}
  proc CFRunLoopSourceSignal(source: pointer) {.importc.}
  proc CFRunLoopSourceInvalidate(source: pointer) {.importc.}
  proc CFRunLoopWakeUp(loop: pointer) {.importc.}
  proc CFRunLoopRunInMode(
    mode: pointer, seconds: float64, returnAfterSourceHandled: uint8
  ): int32 {.importc.}

  proc CFRetain(value: pointer): pointer {.importc, discardable.}
  proc CFRelease(value: pointer) {.importc.}

  proc performWake(info: pointer) {.cdecl.} =
    # Signalling the source is enough to end the wait; the work stays queued
    # where its sender published it.
    discard info

type
  RenderRunLoopObj = object
    loop: Atomic[pointer]
    source: Atomic[pointer]

  RenderRunLoop* = object
    raw: SharedPtr[RenderRunLoopObj]

proc `=destroy`(obj: RenderRunLoopObj) {.raises: [].} =
  when defined(macosx) and not defined(ios):
    let objPtr = addr obj
    let source = objPtr.source.load(moAcquire)
    if not source.isNil:
      CFRelease(source)
    let loop = objPtr.loop.load(moAcquire)
    if not loop.isNil:
      CFRelease(loop)

proc newRenderRunLoop*(): RenderRunLoop =
  result.raw = newSharedPtr(RenderRunLoopObj)

proc attachCurrentThread*(runLoop: RenderRunLoop): bool =
  ## Install the wake source on the calling thread's run loop. Call once,
  ## from the thread that will `waitForWork`. Returns false where run loops
  ## are unavailable.
  when defined(macosx) and not defined(ios):
    if runLoop.raw.isNil or not runLoop.raw[].source.load(moAcquire).isNil:
      return false
    var context = CFRunLoopSourceContext(perform: cast[pointer](performWake))
    let source = CFRunLoopSourceCreate(nil, 0, addr context)
    if source.isNil:
      return false
    let loop = CFRunLoopGetCurrent()
    CFRunLoopAddSource(loop, source, kCFRunLoopCommonModes)
    CFRetain(loop)
    runLoop.raw[].loop.store(loop, moRelease)
    runLoop.raw[].source.store(source, moRelease)
    result = true
  else:
    discard runLoop

proc detachCurrentThread*(runLoop: RenderRunLoop) =
  ## Stop delivering wakes. The source stays allocated until the last copy of
  ## `runLoop` is gone, so a concurrent `wake` never touches freed memory.
  when defined(macosx) and not defined(ios):
    if not runLoop.raw.isNil:
      let source = runLoop.raw[].source.load(moAcquire)
      if not source.isNil:
        CFRunLoopSourceInvalidate(source)
  else:
    discard runLoop

proc wake*(runLoop: RenderRunLoop) =
  ## End the attached thread's current or next `waitForWork`. Safe from any
  ## thread; publish the work before waking.
  when defined(macosx) and not defined(ios):
    if runLoop.raw.isNil:
      return
    let source = runLoop.raw[].source.load(moAcquire)
    if source.isNil:
      return
    CFRunLoopSourceSignal(source)
    CFRunLoopWakeUp(runLoop.raw[].loop.load(moAcquire))
  else:
    discard runLoop

proc waitForWork*(runLoop: RenderRunLoop) =
  ## Run the calling thread's run loop until a wake or another source, such
  ## as a display link, has been handled.
  when defined(macosx) and not defined(ios):
    discard runLoop
    discard CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0e10, 1)
  else:
    discard runLoop
