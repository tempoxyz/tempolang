#!/usr/bin/env python3
# Skewed recipients for scripts/storage/load.sh (r3 regions' bench, docs/engine/r3.md
# "Regions"): N of a state-bloat dump's unsignable holders whose TIP-20
# balance slot (keccak256(pad32(holder) || pad32(9))) starts with the given
# hex prefix (P nibbles: about 16^P holders tried per one kept), as a txgen
# literal address pool (YAML list), so every transfer writes under one
# subtrie of each token's storage trie.
#   skew_holders.py PREFIX N [SIGNABLE [HOLDERS]]   prints "- 0x..." lines
#   skew_holders.py --pool LIST PRESET              PRESET's existing_recipients
#                                                   pool becomes LIST's addresses
#                                                   (scripts/storage/load.sh
#                                                   SKEW_RECIPIENTS)
# Holders are txgen's fast pool: holder i (i >= SIGNABLE) is the last 20
# bytes of keccak256(keccak256(mnemonic) || u64be(i)) (scripts/storage/holders.py).
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import holders as H

def pool(lst, preset):
    addrs = [l.strip()[2:] for l in open(lst) if l.strip().startswith("- 0x")]
    if not addrs:
        sys.exit("skew_holders: no addresses in " + lst)
    lines = open(preset).read().split("\n")
    try:
        i = lines.index("  existing_recipients:")
    except ValueError:
        sys.exit("skew_holders: no existing_recipients pool in " + preset)
    j = i + 1
    while j < len(lines) and (lines[j].startswith("    ") or lines[j] == ""):
        j += 1
    body = ["    addresses:"] + ["      - \"%s\"" % a for a in addrs]
    open(preset, "w").write("\n".join(lines[:i + 1] + body + [""] + lines[j:]))

def main():
    if sys.argv[1] == "--pool":
        return pool(sys.argv[2], sys.argv[3])
    pre = sys.argv[1].lower()
    n = int(sys.argv[2])
    start = int(sys.argv[3]) if len(sys.argv) > 3 else 10000
    end = int(sys.argv[4]) if len(sys.argv) > 4 else 1 << 40
    seed = H.keccak256(H.MNEMONIC)
    got = 0
    i = start
    while got < n and i < end:
        a = H.fast_holder(seed, i)
        slot = H.bal_slot(a)
        if slot.hex().startswith(pre):
            print("- 0x" + a.hex())
            got += 1
        i += 1
    if got < n:
        sys.exit("skew_holders: only %d of %d below holder %d" % (got, n, end))

if __name__ == "__main__":
    main()
