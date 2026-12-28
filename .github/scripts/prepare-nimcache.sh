#!/usr/bin/env bash
# Run after restoring a compiler cache. Libbacktrace reads a template only when
# its generated header is missing. With native debug information, Nim numbers
# every file it reads in each C file, so skipping that read renumbers them all
# and recompiles everything. Remove the header to read the template every time.
set -euo pipefail

mkdir -p deps/.nimcache
find deps/.nimcache -type d -name nim-libbacktrace -prune -exec rm -rf {} +
