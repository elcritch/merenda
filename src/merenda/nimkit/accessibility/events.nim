## Notifications emitted by accessible elements.
import sigils/[core, selectors]
from ./values import AccessibilityNotification

when defined(merendaNimkitDynlib):
  # Native views deliver their signals through their shared Sigils agent.
  type View = DynamicAgent
else:
  from ../view/viewbase import View

protocol AccessibilityEvents:
  proc accessibilityNotificationPosted*(
    view: View, notification: AccessibilityNotification
  ) {.signal.}
