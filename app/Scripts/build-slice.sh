#!/bin/bash
# Build one architecture on a clean runner. Bundle and sign only after merging.
set -euo pipefail
cd "$(dirname "$0")/.."
arch="${1:?Specify arm64 or x86_64}"
case "$arch" in arm64|x86_64) ;; *) exit 2;; esac
swift package resolve
git diff --exit-code -- Package.resolved
# SwiftPM looks for .module at the bundle root. Packaged resources live in Contents/Resources.
overlay=$(python3 Scripts/minibar-overlay.py --release)
args=(-c release --arch "$arch" --force-resolved-versions -Xswiftc -vfsoverlay -Xswiftc "$overlay" -Xswiftc -gnone)
products=(CodexBar CodexBarCLI CodexBarClaudeWatchdog CodexBarClaudeWebProbe)
for product in "${products[@]}"; do
  swift build "${args[@]}" --product "$product"
done
bin=$(swift build -c release --arch "$arch" --show-bin-path)
cd "$bin"
for product in "${products[@]}"; do
  lipo -verify_arch "$arch" "$product"
  xcrun strip -x "$product"
done
items=("${products[@]}")
if [[ "$arch" == arm64 ]]; then
  items+=(Sparkle.framework *.bundle)
fi
COPYFILE_DISABLE=1 tar -czf "${RUNNER_TEMP:?}/$arch.tgz" "${items[@]}"
