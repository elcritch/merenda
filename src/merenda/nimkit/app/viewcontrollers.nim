## View-controller infrastructure for NimKit applications.
##
## A `ViewController` owns or lazily builds one `View`, coordinates view lifecycle
## callbacks, and participates in the responder chain. It is intended for content
## construction and orchestration that does not belong directly in a `View`
## subclass: represented-object routing, command validation, undo-manager lookup,
## and child-controller containment.
##
## View controllers complement plain view composition. A controller can vend a
## reusable panel, a document-backed content view, or a split/sidebar composition,
## while the actual widgets remain ordinary `View` instances. `WindowController`
## can install a `ViewController` as window content, and `Document` seeds
## document-owned content controllers with the document as their represented
## object.
##
## The public contract is deliberately backend-free: native handles belong to
## windows, views, and platform adapters, not to view controllers.

when defined(merendaNimkitDynlib):
  import sigils/[core, selectors]
  from ../responder/responders import Responder
  from ../view/viewclasses import View
  from ../../foundation/undomanagers import UndoManager
else:
  import std/options

  import sigils/core

  import ../core/selectors
  import ./undonotifications
  import ../responder/responders
  import ../view/views

type ViewController* = ref object of Responder
  ## Owns view construction and lifecycle for a view subtree.
  ##
  ## `ViewController` is also a responder. Its owned view is routed to the
  ## controller first, then onward to the parent controller, superview, window, or
  ## existing next responder as appropriate. Subclass it when view construction or
  ## command behavior needs identity and lifecycle without baking that logic into a
  ## `View` subclass.
  xView: View
  xDelegate: DynamicAgent
  xRepresentedObject: DynamicAgent
  xParentViewController: ViewController
  xChildViewControllers: seq[ViewController]
  xUndoManager: UndoManager
  xViewVisible: bool
  xAppearing: bool
  xDisappearing: bool
  xTearingDown: bool

protocol ViewControllerLoading {.selectorScope: protocol.}:
  method makeView*(): View {.optional.}
    ## Builds the controller's view when `loadView` is first called.
    ##
    ## Implement this on a controller subclass to construct the view tree lazily.
    ## Returning `nil` falls back to `newView()`.

protocol ViewControllerDelegate:
  method viewControllerWillLoadView*(controller: ViewController) {.optional.}
    ## Runs before lazy view construction starts.

  method viewControllerDidLoadView*(controller: ViewController) {.optional.}
    ## Runs after the controller has installed its loaded view.

  method viewControllerWillAppear*(controller: ViewController) {.optional.}
    ## Runs before the controller's view becomes visible.

  method viewControllerDidAppear*(controller: ViewController) {.optional.}
    ## Runs after the controller's view becomes visible.

  method viewControllerWillDisappear*(controller: ViewController) {.optional.}
    ## Runs before the controller's visible view is removed or hidden.

  method viewControllerDidDisappear*(controller: ViewController) {.optional.}
    ## Runs after the controller's view is no longer visible.

  method viewControllerDidChangeRepresentedObject*(
    controller: ViewController
  ) {.optional.} ## Runs after `representedObject` changes.

  method viewControllerWillTeardown*(controller: ViewController) {.optional.}
    ## Runs before teardown removes children, view observations, and hosted views.

  method viewControllerDidTeardown*(controller: ViewController) {.optional.}
    ## Runs after teardown has detached controller-owned state.

  method viewControllerDidAddChild*(
    controller: ViewController, child: ViewController
  ) {.optional.} ## Runs after a child controller is added.

  method viewControllerDidRemoveChild*(
    controller: ViewController, child: ViewController
  ) {.optional.} ## Runs after a child controller is removed.

protocol ViewControllerEvents:
  proc willLoadView*(controller: ViewController) {.signal.}
    ## Emitted before lazy view construction starts.

  proc didLoadView*(controller: ViewController, view: View) {.signal.}
    ## Emitted after lazy view construction installs `view`.

  proc willAppear*(controller: ViewController) {.signal.}
    ## Emitted before the controller enters the visible lifecycle state.

  proc didAppear*(controller: ViewController) {.signal.}
    ## Emitted after the controller enters the visible lifecycle state.

  proc willDisappear*(controller: ViewController) {.signal.}
    ## Emitted before the controller leaves the visible lifecycle state.

  proc didDisappear*(controller: ViewController) {.signal.}
    ## Emitted after the controller leaves the visible lifecycle state.

  proc didChangeRepresentedObject*(
    controller: ViewController, representedObject: DynamicAgent
  ) {.signal.} ## Emitted after the controller's represented object changes.

  proc willTeardown*(controller: ViewController) {.signal.}
    ## Emitted before teardown detaches controller-owned state.

  proc didTeardown*(controller: ViewController) {.signal.}
    ## Emitted after teardown detaches controller-owned state.

  proc didAddChildViewController*(
    controller: ViewController, child: ViewController
  ) {.signal.} ## Emitted after `child` is added.

  proc didRemoveChildViewController*(
    controller: ViewController, child: ViewController
  ) {.signal.} ## Emitted after `child` is removed.

when not defined(merendaNimkitDynlib):
  include ./private/viewcontrollersimpl
