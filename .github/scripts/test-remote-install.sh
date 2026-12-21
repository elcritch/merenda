#!/usr/bin/env bash
# Exercise the standalone installer against the actual native release archive.
set -euo pipefail

archive=${1:?expected archive path}
helper=${2:?expected original helper path}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export KOSMO_RELEASE_BASE_URL="file://$scratch"
export KOSMO_INSTALL_DIR="$scratch/agent bin"
ln -s "$PWD/$archive" "$scratch/${archive##*/}"
(
  cd "$scratch"
  if command -v sha256sum >/dev/null; then
    sha256sum "${archive##*/}"
  else
    shasum -a 256 "${archive##*/}"
  fi
) > "$scratch/SHA256SUMS.txt"

sh install_remote.sh
installed="$KOSMO_INSTALL_DIR/kosmo-remote"
test -x "$installed"
cmp "$helper" "$installed"
test "$(ls -A "$KOSMO_INSTALL_DIR")" = kosmo-remote

# A failed update must leave the previous executable intact.
echo "bad-checksum  ${archive##*/}" > "$scratch/SHA256SUMS.txt"
if sh install_remote.sh 2> "$scratch/error"; then
  echo "Accepted an invalid checksum for $archive" >&2
  exit 1
fi
grep -q 'checksum verification failed' "$scratch/error"
cmp "$helper" "$installed"
