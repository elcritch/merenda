#!/usr/bin/env bash

set -euo pipefail

atlasInstallDir="${ATLAS_INSTALL_DIR:-$HOME/.local/bin}"
mkdir -p "$atlasInstallDir"

if [[ "${RUNNER_OS:-}" == Windows ]]; then
  atlasWindowsArchive=atlas-windows-amd64.zip
  atlasWindowsWorkDir="$(mktemp -d)"
  trap 'rm -rf "$atlasWindowsWorkDir"' EXIT
  curl --connect-timeout 30 --max-time 180 --retry 4 --retry-all-errors -fsSL \
    "https://github.com/nim-lang/atlas/releases/latest/download/$atlasWindowsArchive" \
    -o "$atlasWindowsWorkDir/$atlasWindowsArchive"

  # Windows ships bsdtar with ZIP support. Git Bash may have no unzip command.
  atlasWindowsSystemRoot="$(cygpath -u "${SYSTEMROOT:-$SystemRoot}")"
  "$atlasWindowsSystemRoot/System32/tar.exe" \
    -xf "$(cygpath -w "$atlasWindowsWorkDir/$atlasWindowsArchive")" \
    -C "$(cygpath -w "$atlasWindowsWorkDir")"
  cp "$atlasWindowsWorkDir/${atlasWindowsArchive%.zip}/"{atlas.exe,atlas-run.exe,cacert.pem,libcrypto-1_1-x64.dll,libssl-1_1-x64.dll} \
    "$atlasInstallDir/"
  "$atlasInstallDir/atlas.exe" --version
  "$atlasInstallDir/atlas-run.exe" --version
  exit 0
fi

for atlasAttempt in 1 2 3 4 5; do
  if curl \
      --connect-timeout 30 \
      --max-time 180 \
      --retry 3 \
      --retry-delay 2 \
      -fsSL \
      https://raw.githubusercontent.com/nim-lang/atlas/HEAD/install.sh |
      ATLAS_INSTALL_DIR="$atlasInstallDir" bash -; then
    exit 0
  fi
  if ((atlasAttempt < 5)); then
    echo "Atlas installation attempt $atlasAttempt failed; retrying" >&2
    sleep "$((atlasAttempt * 2))"
  fi
done

echo "Atlas installation failed after 5 attempts" >&2
exit 1
