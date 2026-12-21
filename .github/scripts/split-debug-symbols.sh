#!/usr/bin/env bash
# Shared by the ELF and MinGW packagers.
split_debug_symbols() {
  local prefix=$1 symbols=$2 binary debug sections
  shift 2
  mkdir -p "$symbols"
  for binary in "$@"; do
    debug="$symbols/${binary##*/}.debug"
    "${prefix}objcopy" --only-keep-debug "$binary" "$debug"
    if ! "${prefix}objdump" -h "$debug" |
      awk '$2 == ".debug_info" && $3 !~ /^0+$/ { found = 1 } END { exit !found }'; then
      echo "Missing DWARF information in $debug." >&2
      return 1
    fi
    "${prefix}objcopy" --strip-debug --add-gnu-debuglink="$debug" "$binary"
    sections=$("${prefix}objdump" -h "$binary")
    if ! awk '
      $2 == ".debug_info" { debug = 1 }
      $2 == ".gnu_debuglink" { link = 1 }
      END { exit (debug || !link) }
    ' <<< "$sections"; then
      echo "Failed to split debug information from $binary." >&2
      return 1
    fi
  done
}
