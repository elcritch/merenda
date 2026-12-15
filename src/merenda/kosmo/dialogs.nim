## Appearance and ownership for Kosmo's modal windows.

import sigils/core
import merenda/nimkit/[app, themes]

proc updateDialogAppearance(dialog: Window, appearance: Appearance) {.slot.} =
  dialog.setAppearance(appearance)

proc followDialogOwner*(dialog, owner: Window) =
  ## Registering a modal window replaces its inherited appearance with the
  ## application's. Keep the owner's theme and fonts through registration.
  dialog.setAppearance(owner.effectiveAppearance())
  owner.connect(didChangeEffectiveAppearance, dialog, updateDialogAppearance)

proc attachDialog*(owner, dialog: Window) =
  ## Sheets use beginModalSheet for ownership. Other dialogs close with their owner.
  if owner.isNil:
    return
  dialog.followDialogOwner(owner)
  owner.addChildWindow(dialog)
