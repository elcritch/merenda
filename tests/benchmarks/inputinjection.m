// Posts synthetic AppKit input to this process's event queue for
// benchmark_input_latency_native. The post functions are safe to call from a
// background thread.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <mach/mach_time.h>
#import <objc/runtime.h>
#import <os/lock.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <time.h>

static const short MerendaScrollSubtype = 0x4d53;

typedef struct {
  const char *stage;
  uint64_t ticks, thread, identity, detail;
} InputProbeEvent;

static os_unfair_lock traceLock = OS_UNFAIR_LOCK_INIT;
static InputProbeEvent trace[16384];
static size_t traceCount;
static BOOL traceFinished;
static _Atomic uint64_t drawableSequence;

static void record(const char *stage, uint64_t identity, uint64_t detail,
                   uint64_t ticks) {
  if (!ticks)
    ticks = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  uint64_t thread = 0;
  pthread_threadid_np(NULL, &thread);
  os_unfair_lock_lock(&traceLock);
  if (!traceFinished) {
    if (traceCount < sizeof(trace) / sizeof(*trace))
      trace[traceCount] = (InputProbeEvent){stage, ticks, thread, identity, detail};
    ++traceCount;
  }
  os_unfair_lock_unlock(&traceLock);
}

const InputProbeEvent *merendaFinishInputProbe(size_t *count) {
  os_unfair_lock_lock(&traceLock);
  traceFinished = YES;
  *count = traceCount;
  os_unfair_lock_unlock(&traceLock);
  return traceCount <= sizeof(trace) / sizeof(*trace) ? trace : NULL;
}

static id<CAMetalDrawable> (*originalNextDrawable)(CAMetalLayer *, SEL);
static NSUInteger maximumDrawables;

static void tracePresentation(id<CAMetalDrawable> drawable, uint64_t layerId,
                              uint64_t sequence) {
  [drawable addPresentedHandler:^(id<MTLDrawable> displayed) {
    // Metal host time and Nim's MonoTime both use the Mach absolute clock.
    CFTimeInterval seconds = displayed.presentedTime;
    record(seconds > 0 ? "drawable-displayed" : "drawable-dropped", layerId,
           sequence, (uint64_t)(seconds * 1e9));
  }];
}

static id<CAMetalDrawable> traceNextDrawable(CAMetalLayer *layer, SEL selector) {
  if (maximumDrawables && layer.maximumDrawableCount != maximumDrawables)
    layer.maximumDrawableCount = maximumDrawables;
  const uint64_t layerId = (uintptr_t)layer;
  const uint64_t sequence = atomic_fetch_add_explicit(&drawableSequence, 1, memory_order_relaxed);
  record("drawable-start", layerId, sequence, 0);
  id<CAMetalDrawable> drawable = originalNextDrawable(layer, selector);
  record(drawable ? "drawable-ready" : "drawable-unavailable", layerId, sequence, 0);
  tracePresentation(drawable, layerId, sequence);
  return drawable;
}

static id<CAMetalDrawable> (*originalLinkDrawable)(id, SEL);

// A CAMetalDisplayLink offers a drawable that is already available, so the
// renderer never waits for it. FigDraw reads it once per update, just before
// rendering the frame on the same thread.
static id<CAMetalDrawable> traceLinkDrawable(id update, SEL selector) {
  id<CAMetalDrawable> drawable = originalLinkDrawable(update, selector);
  CAMetalLayer *layer = drawable.layer;
  if (maximumDrawables && layer.maximumDrawableCount != maximumDrawables)
    layer.maximumDrawableCount = maximumDrawables;
  const uint64_t layerId = (uintptr_t)layer;
  const uint64_t sequence = atomic_fetch_add_explicit(&drawableSequence, 1, memory_order_relaxed);
  const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  record("drawable-start", layerId, sequence, now);
  record(drawable ? "drawable-ready" : "drawable-unavailable", layerId, sequence, now);
  tracePresentation(drawable, layerId, sequence);
  return drawable;
}

void merendaTraceMetalDrawables(unsigned int drawableCount) {
  // This process runs only the benchmark. Install before creating any windows
  // so startup waits and waits in other windows are captured too.
  maximumDrawables = drawableCount;
  Method method = class_getInstanceMethod([CAMetalLayer class], @selector(nextDrawable));
  originalNextDrawable = (void *)method_getImplementation(method);
  method_setImplementation(method, (IMP)traceNextDrawable);
  Class updates = NSClassFromString(@"CAMetalDisplayLinkUpdate");
  if (updates) {
    Method linkMethod = class_getInstanceMethod(updates, @selector(drawable));
    originalLinkDrawable = (void *)method_getImplementation(linkMethod);
    method_setImplementation(linkMethod, (IMP)traceLinkDrawable);
  }
}

int merendaPrepareInjector(void) {
  // Keep the stimulus timely under CPU load. The injector sleeps between posts.
  return pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}

void merendaWaitForInputDeadline(uint64_t nanoseconds) {
  mach_timebase_info_data_t timebase;
  mach_timebase_info(&timebase);
  uint64_t deadline = (uint64_t)(((__uint128_t)nanoseconds * timebase.denom) / timebase.numer);
  mach_wait_until(deadline);
}

void merendaPostMouseMove(NSInteger windowNumber, double x, double y, int index) {
  @autoreleasepool {
    NSEvent *event = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                        location:NSMakePoint(x, y)
                                   modifierFlags:0
                                       timestamp:[[NSProcessInfo processInfo] systemUptime]
                                    windowNumber:windowNumber
                                         context:nil
                                     eventNumber:0
                                      clickCount:0
                                        pressure:0];
    record("input-post", index, 0, 0);
    [NSApp postEvent:event atStart:NO];
  }
}

// AppKit routes scroll events built from CGEvents by window-server state, so
// queue an application event and let the monitor below deliver the scroll.
void merendaPostScroll(NSInteger windowNumber, double x, double y, int pixels, int index) {
  @autoreleasepool {
    NSEvent *event = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                        location:NSMakePoint(x, y)
                                   modifierFlags:0
                                       timestamp:[[NSProcessInfo processInfo] systemUptime]
                                    windowNumber:windowNumber
                                         context:nil
                                         subtype:MerendaScrollSubtype
                                           data1:pixels
                                           data2:index];
    record("input-post", index, 0, 0);
    [NSApp postEvent:event atStart:NO];
  }
}

static NSEvent *deliverScroll(NSEvent *event) {
  if ([event subtype] != MerendaScrollSubtype)
    return event;
  NSWindow *target = [event window];
  NSView *content = [target contentView];
  NSPoint point = [content convertPoint:event.locationInWindow fromView:nil];
  NSView *view = [content hitTest:point] ?: content;
  // NimKit scrolls the view under the last
  // pointer position; the real cursor may
  // have moved since the previous post.
  NSEvent *move = [NSEvent
      mouseEventWithType:NSEventTypeMouseMoved
                location:[event locationInWindow]
           modifierFlags:0
               timestamp:[event timestamp]
            windowNumber:[target windowNumber]
                 context:nil
             eventNumber:0
              clickCount:0
                pressure:0];
  [view mouseMoved:move];
  CGEventRef cgEvent = CGEventCreateScrollWheelEvent(
      NULL, kCGScrollEventUnitPixel, 1,
      (int32_t)[event data1]);
  NSEvent *scroll = [NSEvent eventWithCGEvent:cgEvent];
  CFRelease(cgEvent);
  record("input-scroll-delivery-start", event.data2, 0, 0);
  [view scrollWheel:scroll];
  record("input-scroll-delivery-end", event.data2, 0, 0);
  return nil;
}

// Call on the main thread before posting. Synthetic moves reach the view only
// while its window is key; accepting moved events routes them without relying
// on the window server's tracking-area state.
NSInteger merendaPrepareInputWindow(void *nsWindow, void *companion) {
  NSWindow *window = (__bridge NSWindow *)nsWindow;
  [NSApp activateIgnoringOtherApps:YES];
  [(__bridge NSWindow *)companion orderFront:nil];
  [window makeKeyAndOrderFront:nil];
  [window setAcceptsMouseMovedEvents:YES];
  [[NSNotificationCenter defaultCenter]
      addObserverForName:NSWindowDidChangeOcclusionStateNotification
                  object:window
                   queue:nil
              usingBlock:^(NSNotification *notification) {
                NSWindow *target = notification.object;
                BOOL visible = (target.occlusionState & NSWindowOcclusionStateVisible) != 0;
                record("window-visible", visible, 0, 0);
              }];
  [NSEvent
      addLocalMonitorForEventsMatchingMask:NSEventMaskApplicationDefined
                                   handler:^NSEvent *(NSEvent *event) {
                                     return deliverScroll(event);
                                   }];
  return window.windowNumber;
}

// Keep sending the same scroll input while an opaque window completely
// covers the target. Ordering it in front leaves the target key.
void merendaCoverWindow(void *nsWindow, int covered) {
  NSWindow *window = (__bridge NSWindow *)nsWindow;
  dispatch_async(dispatch_get_main_queue(), ^{
    static NSWindow *cover;
    if (covered) {
      cover = [[NSWindow alloc] initWithContentRect:NSInsetRect(window.frame, -5, -5)
                                         styleMask:NSWindowStyleMaskBorderless
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
      cover.opaque = YES;
      cover.backgroundColor = NSColor.windowBackgroundColor;
      cover.hasShadow = NO;
      [cover orderFront:nil];
    } else {
      [cover close];
      cover = nil;
    }
    record("window-covered", covered, 0, 0);
  });
}

// Deactivates or reactivates the application from any thread, as switching to
// another application and back would.
void merendaSetApplicationActive(void *nsWindow, int active) {
  NSWindow *window = (__bridge NSWindow *)nsWindow;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (active) {
      [NSApp activateIgnoringOtherApps:YES];
      [window makeKeyAndOrderFront:nil];
    } else {
      [NSApp deactivate];
    }
  });
}

// Resizes the window on the main thread, alternating its width.
void merendaResizeWindow(void *nsWindow, double deltaWidth) {
  NSWindow *window = (__bridge NSWindow *)nsWindow;
  dispatch_async(dispatch_get_main_queue(), ^{
    NSRect frame = [window frame];
    frame.size.width += deltaWidth;
    [window setFrame:frame display:YES];
  });
}
