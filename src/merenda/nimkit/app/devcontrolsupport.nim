## Shared libraries include the adapter, but only instrumented builds
## automatically start a listener from environment variables.
const devControlAvailable* =
  defined(merenda.devControl) or (defined(merendaBuildingNimkit) and defined(posix))
