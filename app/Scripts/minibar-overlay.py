"""Expand SwiftUI environment entries for Command Line Tools without SwiftUIMacros.

The Swift compiler reads these temporary files via a virtual filesystem overlay.
Neither the checkout nor the resolved package dependencies are edited.
"""
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
output = root / ".build" / "minibar-overlay"
output.mkdir(parents=True, exist_ok=True)
sources = [root / "Sources/CodexBar/Menu", root / ".build/checkouts/KeyboardShortcuts/Sources"]
files = []


def expand(match):
    name, kind, default = match.groups()
    kind = kind or {"providerCardAction": "ProviderCardAction",
                    "keyboardShortcutsConflictPolicy": "KeyboardShortcuts.ConflictPolicy"}[name]
    return f"""private enum {name}Key: EnvironmentKey {{
        static var defaultValue: {kind} {{ {default or "nil"} }}
    }}
    var {name}: {kind} {{
        get {{ self[{name}Key.self] }}
        set {{ self[{name}Key.self] = newValue }}
    }}"""


if "--release" in sys.argv:
    path = sources[1] / "KeyboardShortcuts/Utilities.swift"
    original = path.read_text()
    lookup = 'Bundle.main.url(forResource: "KeyboardShortcuts_KeyboardShortcuts", withExtension: "bundle")'
    text = original.replace("bundle: .module,", f"bundle: {lookup}.flatMap {{ Bundle(url: $0) }} ?? .module,")
    if text == original:
        raise SystemExit("Review KeyboardShortcuts resource lookup before packaging.")
    replacement = output / "KeyboardShortcuts-Utilities.swift"
    replacement.write_text(text)
    files.append({"type": "file", "name": str(path), "external-contents": str(replacement)})
    sources = []

for source in sources:
    for path in source.rglob("*.swift"):
        original = path.read_text()
        text = re.sub(r"@Entry\s+var (\w+)(?:: ([^ \n]+))?(?: = (.+))?$", expand, original, flags=re.M)
        text = re.sub(r"^#Preview \{.*?^\}", "", text, flags=re.M | re.S)
        if text != original:
            replacement = output / path.name
            if not replacement.exists() or replacement.read_text() != text:
                replacement.write_text(text)
            files.append({"type": "file", "name": str(path), "external-contents": str(replacement)})
overlay = output / "overlay.json"
overlay.write_text(json.dumps({"version": 0, "roots": files}))
print(overlay)
