#!/usr/bin/env bash
# Builds the daemon for Apple silicon and Intel Macs and packs each into a tarball in dist/,
# next to a SHA256SUMS file, ready to upload to a GitHub release.
#
# Usage: scripts/release.sh
# The version comes from build.zig.zon.
set -euo pipefail

cd "$(dirname "$0")/.."

version=$(sed -n 's/^[[:space:]]*\.version = "\(.*\)",.*/\1/p' build.zig.zon)
[ -n "$version" ] || { echo "no .version found in build.zig.zon" >&2; exit 1; }

# Zig finds the macOS SDK only for a native build, so hand it over for the cross build
sdk=$(xcrun --show-sdk-path)
targets=(aarch64-macos x86_64-macos)

rm -rf dist
mkdir -p dist
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

for target in "${targets[@]}"; do
  name="something-daemon-$version-$target"
  echo "==> $name"

  zig build daemon -Doptimize=ReleaseFast -Dtarget="$target" -Dsdk="$sdk" --prefix "$stage/$target"

  mkdir -p "$stage/$name"
  cp "$stage/$target/bin/something-daemon" "$stage/$name/"
  tar -C "$stage" -czf "dist/$name.tar.gz" "$name"
done

(cd dist && shasum -a 256 ./*.tar.gz | sed 's| \./| |' | tee SHA256SUMS)
