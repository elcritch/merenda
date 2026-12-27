#!/usr/bin/env bash
set -euo pipefail

arch=${1:?expected target architecture}
prefix=${2:?expected absolute installation prefix}
case "$arch" in
  arm64) target=darwin64-arm64-cc ;;
  x86_64) target=darwin64-x86_64-cc ;;
  *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac

version=3.5.10
sha256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
archive=openssl-$version.tar.gz
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
curl --fail --silent --show-error --location --retry 3 \
  "https://github.com/openssl/openssl/releases/download/openssl-$version/$archive" \
  --output "$archive"
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
tar -xzf "$archive"
cd "openssl-$version"
export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-13.0}
./Configure "$target" no-shared no-module no-tests --prefix="$prefix" --libdir=lib
make -j"$(sysctl -n hw.ncpu)" build_libs
make install_dev
cp LICENSE.txt "$prefix/LICENSE.txt"
for library in libssl libcrypto; do
  xcrun lipo "$prefix/lib/$library.a" -verify_arch "$arch"
done
