--path:
  "../src"
--path:
  "../apps"
--define:
  "figdraw.vulkanReadback"
--define:
  "nimkitIgnoreEnvOverrides"
--define:
  "merendaTests"

# Keep source locations in test failures.
switch("debugger", "native")

when defined(nimkitSanitizers):
  switch("define", "noSignalHandler")
  switch("define", "useMalloc")
  switch("passC", "-fsanitize=address,undefined -fno-omit-frame-pointer")
  switch("passL", "-fsanitize=address,undefined")
