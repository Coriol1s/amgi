#!/usr/bin/env python3
"""Fails when a widget's gallery name or description isn't one plain string.

WidgetKit crashes the whole widget extension on a name built with interpolation,
and then every widget disappears from the gallery. The compiler allows it, so
the build has to check.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FOLDERS = ["AmgiFeatures/Sources/WidgetFeature", "AmgiApp/Sources/Widgets"]
CALL = re.compile(r"\.(configurationDisplayName|description)\(\s*")
PLAIN = re.compile(r'"(?:[^"\\]|\\[^(])*"\s*\)')

bad, names = [], 0
for folder in FOLDERS:
    for path in sorted((ROOT / folder).rglob("*.swift")):
        text = path.read_text()
        for call in CALL.finditer(text):
            names += call[1] == "configurationDisplayName"
            if not PLAIN.match(text, call.end()):
                line = text.count("\n", 0, call.start()) + 1
                bad.append(f"{path.relative_to(ROOT)}:{line}: .{call[1]} must be one plain string, without interpolation")

if bad or not names:
    print("\n".join(bad) or "No widget names found: has a folder moved?")
    sys.exit(1)
print(f"{names} widget names checked")
