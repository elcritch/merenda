version       = "0.40.5"
author        = "Jaremy Creechley"
description   = "Nim-native UI toolkit"
license       = "BSD-3-Clause"
srcDir        = "src"

# Dependencies
requires "nim >= 2.4.4"
requires "msgpack4nim"
requires "parsetoml >= 0.7.2"
requires "chronicles >= 0.4"
requires "chroniclers >= 0.6"
requires "crunchy >= 0.1.11"
# FigDraw shares HarfNim typefaces across render threads.
# Use the release branch for the Siwin Vulkan startup fix until 0.55.1 is tagged.
requires "gh:elcritch/figdraw#chore/siwin-optional-vulkan [siwin]"
requires "gh:nimbase/harfnim >= 0.4.0"
requires "gh:elcritch/harfbuzzy >= 0.8.5 [runtime]"
# Use Sigils PR #102 until 0.45.0 is tagged.
requires "gh:elcritch/sigils#fix/teardown-frees-sources [binny, sigNameAsString, closures, siwin]"
requires "gh:elcritch/thetos >= 0.17.3"
requires "kiwiberry ^= 0.6.1"
requires "cborious"
requires "unicodedb >= 0.14.0"
requires "gh:elcritch/matter >= 0.6.2"
requires "reni >= 0.5.0"
requires "gh:elcritch/terminex == 0.5.1"
requires "libbacktrace"
requires "zippy >= 0.10.20"
requires "stylus == 0.1.5"
# Builds the NimKit shared library and its Nim bindings.
requires "gh:elcritch/binny >= 0.15.1"

feature "dynlib":
  # The consumer enables the generated NimKit bindings through build/tasks.nims.
  requires "nim >= 2.4.4"

feature "nifDemo":
  requires "gh:openpeeps/openparser >= 0.4.1"

feature "uirelays":
  requires "gh:nim-lang/uirelays#688dd44"

feature "windowsCrossBuild":
  # Siwin selects Winim only when Atlas runs on Windows.
  requires "winim >= 3.9.4"

feature "chronos":
  requires "gh:elcritch/nim-chronos#dev-openssl"

feature "terminal":
  # Terminex's threaded sessions use Chronos.
  requires "gh:elcritch/nim-chronos#dev-openssl"

feature "mermaid":
  requires "gh:ghazalialshafi/nimaid#bd5d7cbccae487b2bda3aed7a9095ba609718654"

feature "yoggy":
  # Yoggy's documentation browser uses only Merenda's core dependencies.
  requires "nim >= 2.4.4"

feature "references":
  requires "https://github.com/ravynsoft/ravynos"
  requires "https://github.com/elcritch/figuro"
  requires "https://github.com/treeform/windy"
