## Import first in a test runner to keep its native windows from taking focus.
##
## Run the tests with `MERENDA_BACKGROUND=0` to let their windows activate.
import std/os
import merenda/nimkit/app/backgroundpresentation

if not existsEnv(MerendaBackgroundEnv):
  putEnv(MerendaBackgroundEnv, "1")
