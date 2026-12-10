#!/usr/bin/env python3
"""Exact-text replacements that fail loudly: patch.py FILE <<< JSON [[old, new], ...]"""
import json, sys
path = sys.argv[1]
pairs = json.load(sys.stdin)
s = open(path).read()
for old, new in pairs:
    n = s.count(old)
    if n != 1:
        sys.exit(f"{path}: expected exactly one match, found {n}: {old[:80]!r}")
    s = s.replace(old, new)
open(path, "w").write(s)
print(f"{path}: {len(pairs)} replacement(s)")
