when defined(merendaNimkitDynlib):
  from sigils/selectors import DynamicAgent
  from ../responder/responders import Responder
  from ./viewcontrollers import ViewController
else:
  import std/options

  import sigils/core

  import ../core/selectors
  import ../responder/responders
  import ./application
  import ./viewcontrollers
  import ./windows

type WindowController* = ref object of Responder
  windowRef: Responder
  xViewController: ViewController
  xForwardedWindowDelegate: DynamicAgent
  xForwardedNextResponder: Responder
  xDelegate: DynamicAgent
  xDocumentDisplayName: string
  xWindowTitle: string
  xHasWindowTitle: bool

when not defined(merendaNimkitDynlib):
  include ./private/windowcontrollersimpl
