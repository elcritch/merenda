## Asynchronous URL-backed assets cached in the platform application cache.

import ./urlassettypes
export urlassettypes except newPendingUrlAsset, completeUrlAsset, failUrlAsset

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ../nimkit/dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  # Keep the loader, worker and owning Sigils queue in the library, including
  # when a client polls or closes a loader after the application loop stops.
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_urlassets"
  else:
    include merenda_nimkit_urlassets
else:
  import ./urlassetdownloads
  export urlassetdownloads
