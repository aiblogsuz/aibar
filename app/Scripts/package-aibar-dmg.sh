#!/bin/bash
# One read-only image for Intel and Apple Silicon, assembled from the same source commit.
set -euo pipefail
cd "$(dirname "$0")/.."
source version.env
slices="${1:?Directory with arm64.tgz and x86_64.tgz}"
output="${2:?Output directory}"
mkdir -p "$output"
output=$(cd "$output" && pwd)
stage=$(mktemp -d)
mounted=false
cleanup() {
  if [[ "$mounted" == true ]]; then hdiutil detach "$stage/mount" -quiet || return; fi
  rm -rf "$stage"
}
trap cleanup EXIT
for arch in arm64 x86_64; do
  mkdir "$stage/$arch"
  tar -xzf "$slices/$arch.tgz" -C "$stage/$arch"
done
bin="$stage/arm64"
for product in CodexBar CodexBarCLI CodexBarClaudeWatchdog CodexBarClaudeWebProbe; do
  lipo -create "$bin/$product" "$stage/x86_64/$product" -output "$stage/merged"
  mv "$stage/merged" "$bin/$product"
  chmod +x "$bin/$product"
  lipo -verify_arch arm64 x86_64 "$bin/$product"
done
lipo -verify_arch arm64 x86_64 "$bin/Sparkle.framework/Sparkle"
mkdir "$stage/volume"
app="$stage/volume/aibar.app"
Scripts/build-minibar.sh --universal "$bin" "$app"
ln -s /Applications "$stage/volume/Applications"
dmg="$output/aibar.dmg"
hdiutil create -quiet -volname aibar -fs HFS+ -format UDZO -srcfolder "$stage/volume" "$dmg"
hdiutil verify "$dmg"
hdiutil attach "$dmg" -readonly -nobrowse -mountpoint "$stage/mount" -quiet
mounted=true
test "$(readlink "$stage/mount/Applications")" = /Applications
installed="$stage/mount/aibar.app"
codesign --verify --deep --strict "$installed"
test "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" = "$MARKETING_VERSION"
for binary in MacOS/CodexBar Helpers/CodexBarCLI; do
  CODEXBAR_RESOURCE_SMOKE=1 "$installed/Contents/$binary" | grep -Fx CODEXBAR_RESOURCE_SMOKE_OK
done
Scripts/verify_packaged_app_launch.sh "$installed"
hdiutil detach "$stage/mount" -quiet
mounted=false
Scripts/generate_release_checksum.sh "$dmg"
