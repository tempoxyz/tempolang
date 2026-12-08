#!/usr/bin/env python3
"""bench_rr.py: a bench.sh chain (CHECK=1's W/chain) as Rust tempo's input.

  python3 scripts/node-build/bench_rr.py GENESIS CHAIN GAS_LIMIT OUT_GENESIS OUT_BR

GENESIS is the bench's genesis.json (W/genesis.json: chain spec and
timestamp), CHAIN the CHECK validator's input (W/chain: the genesis lines,
then the timed run's kept chain, W/chain.raw): its A and S lines are the
state the builder started on (the genesis alloc, then the bench's funding,
drivers/node_build.tl nb_fund), its B and R lines the blocks; other lines
are skipped.
OUT_GENESIS is GENESIS with that state as its whole alloc and the bench's
block gas limit (bench.sh's GAS_LIMIT, which its genesis lines carry), so
tempo-reth init computes the builder's block 0; OUT_BR the B and R lines for
scripts/verify/rust_replay.sh run (RR_INIT=genesis). Every account of
GENESIS's own alloc must be among the A lines, else exit 1.
"""
import json
import sys


def word(h):
    h = h[2:] if h.startswith("0x") else h
    return "0x" + h.rjust(64, "0")


def main():
    gen, chain, gl, out_gen, out_br = sys.argv[1:6]
    g = json.load(open(gen))
    orig = {a.lower() for a in g["alloc"]}
    al = {}
    n_a = n_s = n_b = 0
    with open(chain) as f, open(out_br, "w") as br:
        for line in f:
            t = line[:2]
            if t == "A ":
                _, a, bal, nonce, code = line.split()
                e = al.setdefault(a.lower(), {})
                e["balance"] = hex(int(bal, 16))
                e["nonce"] = hex(int(nonce))
                if code not in ("0x", ""):
                    e["code"] = code if code.startswith("0x") else "0x" + code
                n_a += 1
            elif t == "S ":
                _, a, k, v = line.split()
                e = al.setdefault(a.lower(), {"balance": "0x0"})
                e.setdefault("storage", {})[word(k)] = word(v)
                n_s += 1
            elif t in ("B ", "R "):
                br.write(line)
                n_b += t == "B "
    for e in al.values():
        e.setdefault("balance", "0x0")
    miss = orig - set(al)
    if miss:
        print("bench_rr: %d accounts of %s have no A or S line in %s, e.g. %s" % (len(miss), gen, chain, sorted(miss)[0]), file=sys.stderr)
        return 1
    g["alloc"] = al
    g["gasLimit"] = hex(int(gl))
    json.dump(g, open(out_gen, "w"))
    print("bench_rr: %d accounts, %d slots, %d blocks (block 0 included)" % (n_a, n_s, n_b), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
