#!/usr/bin/env bash
# Binny must load the target DLL to read the exported NimKit layouts. Run the
# Windows compiler and its UCRT64 tools together in an isolated Wine prefix.
set -euo pipefail

tools="$RUNNER_TEMP/windows"
mkdir -p "$tools"
cd "$tools"
nim="nim-${NIM_VERSION:?}_x64.zip"
curl -fsSL --retry 3 "https://nim-lang.org/download/$nim" -o "$nim"
echo "72e44ea4d7e8f93211aa5e4e3f339eda1404f0d557691cf1934aac89e99909ea  $nim" | sha256sum -c -
unzip -q "$nim"

base=https://github.com/brechtsanders/winlibs_mingw/releases/download
release=15.2.0posix-14.0.0-ucrt-r7
archive=winlibs-x86_64-posix-seh-gcc-15.2.0-mingw-w64ucrt-14.0.0-r7.zip
curl -fsSL --retry 3 "$base/$release/$archive" -o "$archive"
echo "cb2fbad6162540cdf5e1facdce08d4dac359e8cf64f7f696a99274291763b815  $archive" | sha256sum -c -
unzip -q "$archive"

# BearSSL prepares its C sources with git apply inside the Windows compiler.
git_url=https://github.com/git-for-windows/git/releases/download/v2.56.1.windows.2
curl -fsSL --retry 3 "$git_url/MinGit-2.56.1.2-64-bit.zip" -o mingit.zip
echo "e9a9cad9be796c049d2bf709aadb728d85615011675b8e0c67548bda66f30d28  mingit.zip" | sha256sum -c -
unzip -q mingit.zip -d mingit

export WINEPREFIX="$RUNNER_TEMP/merenda-wine"
winroot="Z:${tools//\//\\}"
export WINEPATH="$winroot\nim-$NIM_VERSION\bin;$winroot\mingw64\bin;$winroot\mingit\cmd"
printf 'WINEPREFIX=%s\nWINEPATH=%s\n' "$WINEPREFIX" "$WINEPATH" >> "$GITHUB_ENV"
wine64=/usr/lib/wine/wine64
xvfb-run -a "$wine64" wineboot.exe -i
"$wine64" nim.exe --version
"$wine64" gcc.exe -dumpmachine
