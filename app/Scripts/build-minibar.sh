#!/bin/bash
# Local menu-only app. Keep the Homebrew installation and signing identity separate.
set -euo pipefail
cd "$(dirname "$0")/.."
source version.env
if [[ "${1:-}" == --universal ]]; then
  bin="${2:?Expected a directory containing merged release products}"
  mkdir -p .build
else
  swift package resolve
  flags=()
  if [[ "$(xcode-select -p)" == *CommandLineTools ]]; then
    flags=(-Xswiftc -vfsoverlay -Xswiftc "$(python3 Scripts/minibar-overlay.py)")
  fi
  for product in CodexBar CodexBarClaudeWatchdog CodexBarClaudeWebProbe CodexBarCLI; do
    swift build --product "$product" "${flags[@]}"
  done
  bin="$(swift build --show-bin-path)"
fi
stage="$(mktemp -d "$PWD/.build/minibar.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/CodexBar.app"
contents="$app/Contents"
mkdir -p "$contents"/{MacOS,Resources,Frameworks,Helpers}
cp "$bin/CodexBar" "$contents/MacOS/"
cp "$bin"/{CodexBarCLI,CodexBarClaudeWatchdog,CodexBarClaudeWebProbe} "$contents/Helpers/"
ditto "$bin/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$contents/MacOS/CodexBar"
for resources in "$bin"/*.bundle; do
  ditto "$resources" "$contents/Resources/$(basename "$resources")"
done
ditto "$bin/CodexBar_CodexBarCore.bundle" "$contents/Helpers/CodexBar_CodexBarCore.bundle"
cp Icon.icns "$contents/Resources/"
if [[ "${1:-}" == --universal ]]; then
  cp LICENSE "$contents/Resources/LICENSE"
  python3 Scripts/acknowledgements.py --text-output "$contents/Resources/THIRD_PARTY_NOTICES"
fi
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.minibar.CodexBar</string>
<key>CFBundleName</key><string>aibar</string>
<key>CFBundleDisplayName</key><string>aibar</string>
<key>CFBundleExecutable</key><string>CodexBar</string>
<key>CFBundleIconFile</key><string>Icon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$MARKETING_VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>SUEnableAutomaticChecks</key><false/>
</dict></plist>
PLIST
# Dia grants access to this executable independently of the menu app. Keep its
# signature deterministic and verify that packaging never changes its identity.
cli="$contents/Helpers/CodexBarCLI"
codesign -fs - --timestamp=none "$cli"
cli_digest="$(shasum -a 256 "$cli")"
codesign -fs - --deep "$app"
codesign --verify --strict --deep "$app"
CODEXBAR_RESOURCE_SMOKE=1 "$contents/MacOS/CodexBar"
if [[ "${1:-}" == --test ]]; then
  # Exercise the cold WebKit callback without opening real account stores.
  home="$stage/home"
  probeID="local.minibar.probe.$(uuidgen)"
  plutil -replace CFBundleIdentifier -string "$probeID" "$contents/Info.plist"
  codesign -fs - "$app"
  mkdir -p "$home/Library/WebKit/$probeID/WebsiteDataStore/11111111-1111-4111-8111-111111111111" "$stage/tmp"
  /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$stage/tmp/" \
    CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1 CODEXBAR_WEBKIT_SMOKE=1 "$app/Contents/MacOS/CodexBar"
  plutil -replace CFBundleIdentifier -string local.minibar.CodexBar "$contents/Info.plist"
  codesign -fs - "$app"
  codesign --verify --strict --deep "$app"
fi
if [[ "$(shasum -a 256 "$cli")" != "$cli_digest" ]]; then
  echo "Packaging changed the signed CodexBarCLI. Check helper signing before installing." >&2
  exit 1
fi
if [[ "${1:-}" == --universal ]]; then
  mv "$app" "${3:?Expected a new destination app path}"
  exit 0
fi
if [[ -e CodexBar.app ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw CodexBar.app/Contents/Info.plist)" == local.minibar.CodexBar ]]
  mv CodexBar.app "$stage/old.app"
fi
mv "$app" ./CodexBar.app

# SwiftPM's default test graph includes the WidgetKit target, which requires
# full Xcode. Use the same linked app objects for the focused CLT tests.
if [[ "${1:-}" == --test ]]; then
  if [[ "$(xcode-select -p)" != *CommandLineTools ]]; then
    ./Scripts/test_fast.sh --filter MiniBarTests
    exit 0
  fi
  dev="$(xcode-select -p)"
  frameworks="$dev/Library/Developer/Frameworks"
  cat > "$stage/TestMinibar.swift" <<'SWIFT'
import Testing
@main struct RunTests {
    static func main() async { await Testing.__swiftPMEntryPoint() as Never }
}
SWIFT
  swiftc -plugin-path "$dev/usr/lib/swift/host/plugins/testing" -parse-as-library -enable-testing \
    -I "$bin/Modules" -I "$bin/CQuickJS.build" -F "$bin" -F "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$bin" \
    -Xlinker -filelist -Xlinker "$bin/CodexBar.product/Objects.LinkFileList" \
    -lsqlite3 -framework Sparkle -o "$stage/MiniTests" \
    Tests/CodexBarTests/MiniBarTests.swift "$stage/TestMinibar.swift"
  DYLD_LIBRARY_PATH="$dev/Library/Developer/usr/lib" CODEXBAR_SUPPRESS_TEST_KEYCHAIN_ACCESS=1 "$stage/MiniTests"
fi
