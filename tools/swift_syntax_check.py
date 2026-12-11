#!/usr/bin/env python3
"""Syntax-only parse of Swift sources with tree-sitter-swift (pip install tree-sitter tree-sitter-swift).
This is NOT a compiler: it catches unbalanced braces and grammar-level mistakes only,
not type errors. Used on hosts without Xcode/swiftc."""
import sys, pathlib
import tree_sitter, tree_sitter_swift
lang = tree_sitter.Language(tree_sitter_swift.language())
parser = tree_sitter.Parser(lang)
bad = 0
files = [p for root in sys.argv[1:] for p in sorted(pathlib.Path(root).rglob('*.swift'))]
for path in files:
    src = path.read_bytes()
    tree = parser.parse(src)
    errors = []
    def walk(n):
        if n.type == 'ERROR' or n.is_missing:
            errors.append(n)
            return
        for c in n.children:
            walk(c)
    walk(tree.root_node)
    if errors:
        bad += 1
        for e in errors[:5]:
            line = src.splitlines()[e.start_point[0]].decode(errors='replace') if e.start_point[0] < len(src.splitlines()) else ''
            print(f"{path}:{e.start_point[0]+1}:{e.start_point[1]+1}: {'missing ' + e.type if e.is_missing else 'parse error'} | {line.strip()[:110]}")
print(f"checked {len(files)} files, {bad} with parse errors")
sys.exit(1 if bad else 0)
