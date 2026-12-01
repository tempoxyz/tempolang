#!/usr/bin/env python3
"""tests/node/state_disk3/gclean.py: the genesis token's pins
(src-tl/node/state_disk3_hot.tl d3h_gc0, d3h_gc1: the block-0 hashes of
presto and moderato) name genesis files that hold no storage under the
expiring-nonce precompile (0x4e4f4e4345 00..), and those files' state roots
are the ones tests/store/vectors/state_roots.txt pins (which the store's
tests compute from them), and the pins are node/import.tl's imp_gh_presto
and imp_gh_moderato (the genesis hashes the importer checks block 0
against). Exit 1 otherwise."""
import json, re, sys
src = open("src-tl/node/state_disk3_hot.tl").read()
pins = re.findall(r'var d3h_gc[0-9]: \[u8; 64\] = "([0-9a-f]{64})"', src)
want = {"tempo_presto": "49d7ec7085e77bf5a403d0fcb4cfc42a4084a89dfff60477579c5e09c9e03c54",
        "tempo_moderato": "ba49153e6f3996a340f3fe3d69e7c0826b717ae672cb115cf0527cada0b78e9e"}
roots = dict(l.split() for l in open("tests/store/vectors/state_roots.txt") if l.strip() and not l.startswith("#"))
ok = sorted(pins) == sorted(want.values())
imp = open("src-tl/node/import.tl").read()
gh = dict(re.findall(r'var imp_gh_(presto|moderato): \[u8; 64\] = "([0-9a-f]{64})"', imp))
if gh.get("presto") != want["tempo_presto"] or gh.get("moderato") != want["tempo_moderato"]:
    print("gclean: the pins differ from node/import.tl imp_gh_*: %s" % gh); ok = False
for name in want:
    g = json.load(open("tests/store/vectors/%s.json" % name))
    alloc = g.get("alloc", g.get("genesis", {}).get("alloc", {}))
    for a, v in alloc.items():
        if a.lower().replace("0x", "").startswith("4e4f4e4345") and v.get("storage"):
            print("gclean: %s holds nonce-precompile storage" % name); ok = False
    if name not in roots:
        print("gclean: %s has no pinned state root" % name); ok = False
print("gclean: pins %s, %s" % (", ".join(pins), "ok" if ok else "FAIL"))
sys.exit(0 if ok else 1)
