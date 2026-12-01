version       = "0.33.1"
author        = "Jaremy Creechley"
description   = "Nim-native UI toolkit"
license       = "BSD-3-Clause"
srcDir        = "src"
bin           = @["merenda/kosmo/kosmo"]

# Dependencies
requires "nim >= 2.2.12"
requires "msgpack4nim"
requires "parsetoml >= 0.7.2"
requires "chronicles >= 0.4"
requires "chroniclers >= 0.6"
requires "crunchy >= 0.1.11"
# This revision loads Vulkan lazily so a missing driver can use OpenGL.
#requires "gh:elcritch/siwin#fix/cocoa-stale-ime-state"
requires "gh:elcritch/figdraw >= 0.49.0 [siwin]"
# Named directly as well: when merenda is itself a dependency, nimble does not
# install what a feature request (figdraw[siwin], sigils[siwin]) brings in.
requires "siwin#aecbec9"
requires "harfbuzzy >= 0.7.1 [runtime]"
requires "sigils >= 0.39.3 [sigNameAsString, closures, siwin]"
# Thetos 0.10.0 fails Sigils 0.39.3's selector exception checks.
requires "gh:elcritch/thetos#cef29ed2044eaf51e131cb2d35425d806f71e5b1"
requires "gh:elcritch/variant#fix/ic-type-ids"
requires "kiwiberry ^= 0.6.1"
requires "cborious"
requires "unicodedb >= 0.14.0"
requires "faststreams >= 0.5.1"
requires "gh:elcritch/nim-markdown#fix/arc-emphasis-ownership [regex]"
requires "regex"   # markdown[regex]'s requirement, as above
requires "gh:elcritch/matter >= 0.6.2"
# A range, not a commit: matter asks for reni >= 0.2.0, and a commit pin here
# makes dependency resolution fail for packages that depend on merenda.
requires "https://github.com/fox0430/reni >= 0.2.0"
requires "gh:elcritch/terminex == 0.4.2"
requires "gh:Araq/iconbundler"
requires "libbacktrace"
requires "zippy >= 0.10.20"
requires "gh:elcritch/dmon-nim >= 0.5.2"
requires "stylus == 0.1.5"
# Builds the NimKit shared library and its Nim bindings.
requires "gh:elcritch/binny >= 0.12.0"

feature "nifDemo":
  requires "gh:openpeeps/openparser >= 0.4.1"

feature "uirelays":
  requires "gh:nim-lang/uirelays#688dd44"

feature "chronos":
  requires "gh:status-im/nim-chronos >= 4.2.0"

feature "terminal":
  # Terminex's threaded sessions use Chronos.
  requires "gh:status-im/nim-chronos >= 4.2.0"

feature "kosmo":
  requires "gh:status-im/nim-chronos >= 4.2.0"
  requires "gh:fox0430/moe#195dcd8946705eb6a7445bebfc3a18b075576aab"

feature "references":
  requires "https://github.com/ravynsoft/ravynos"
  requires "https://github.com/elcritch/figuro"
  requires "https://github.com/treeform/windy"
