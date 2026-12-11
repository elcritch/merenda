version       = "0.36.3"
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
# Follow FigDraw #134 until the synchronized resize changes are released.
requires "gh:elcritch/figdraw#resize-transaction-present [siwin]"
# Release HarfNim's hinting caches when a background layout finishes.
requires "gh:nimbase/harfnim#fix/thread-hint-cache-cleanup"
requires "gh:elcritch/harfbuzzy >= 0.8.3 [runtime]"
requires "gh:elcritch/sigils == 0.41.2 [sigNameAsString, closures, siwin]"
requires "gh:elcritch/thetos >= 0.17.0"
requires "gh:elcritch/variant#fix/ic-type-ids"
requires "kiwiberry ^= 0.6.1"
requires "cborious"
requires "unicodedb >= 0.14.0"
requires "faststreams >= 0.5.1"
requires "gh:elcritch/matter >= 0.6.2"
requires "reni#fbf085a"
requires "gh:elcritch/terminex == 0.4.3"
requires "gh:Araq/iconbundler"
requires "libbacktrace"
requires "zippy >= 0.10.20"
requires "gh:elcritch/dmon-nim >= 0.5.2"
requires "stylus == 0.1.5"
# Builds the NimKit shared library and its Nim bindings.
requires "gh:elcritch/binny >= 0.14.1"

feature "nifDemo":
  requires "gh:openpeeps/openparser >= 0.4.1"

feature "uirelays":
  requires "gh:nim-lang/uirelays#688dd44"

feature "chronos":
  requires "gh:status-im/nim-chronos >= 4.4.0"

feature "terminal":
  # Terminex's threaded sessions use Chronos.
  requires "gh:status-im/nim-chronos >= 4.2.0"

feature "mermaid":
  requires "gh:ghazalialshafi/nimaid#bd5d7cbccae487b2bda3aed7a9095ba609718654"

feature "kosmo":
  requires "gh:status-im/nim-chronos >= 4.2.0"
  requires "gh:fox0430/moe#195dcd8946705eb6a7445bebfc3a18b075576aab"
  requires "gh:ghazalialshafi/nimaid#bd5d7cbccae487b2bda3aed7a9095ba609718654"

feature "yoggy":
  # Yoggy's documentation browser uses only Merenda's core dependencies.
  requires "nim >= 2.2.12"

feature "references":
  requires "https://github.com/ravynsoft/ravynos"
  requires "https://github.com/elcritch/figuro"
  requires "https://github.com/treeform/windy"
