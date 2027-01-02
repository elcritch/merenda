## Import first in a test runner to keep its native windows from taking focus.
##
## Run the tests with `MERENDA_BACKGROUND=0` to let their windows activate.
## Their main menus stay in the window, away from the desktop's global menu,
## unless `MERENDA_GLOBAL_MENU` is set.
import std/os
import merenda/nimkit/app/backgroundpresentation
import merenda/nimkit/controls/globalmenu

if not existsEnv(MerendaBackgroundEnv):
  putEnv(MerendaBackgroundEnv, "1")
if not existsEnv(GlobalMenuEnv):
  putEnv(GlobalMenuEnv, "0")
