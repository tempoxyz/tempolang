#!/usr/bin/env python3
# xe_chain_store.py: a node's chain from its block store (load.sh's
# LOAD_STORE, net/bstore.tl records) rather than its JSON-RPC alone, whose
# ring (RSL_CAP transactions) drops a long run's first blocks: a 300 s run at
# 150k tx/s answers "missing" for blocks 0..3. Writes <out> as
# scripts/engine/xe_chain.sh does ("<n> <hash> <stateRoot> <receiptsRoot>
# <txs>" per height, 0 to the tip), each height 1..tip the store's block,
# checked:
#   - each block's parent hash is the store's hash of the height below (block
#     1's is block 0's, which RPC gave: <rpc> or, read at the node's start
#     before the ring could drop it, <g0>)
#   - every line of <rpc> (xe_chain.sh over RPC before the node stops,
#     XE_CHAIN_HOLES=1: a height the ring dropped has no line) is the store's
#     line at its height, and the ring dropped only a prefix of the chain
#   - <rpc>'s last line is the node's tip then (eth_blockNumber) and <out>
#     ends there, so a run whose ring dropped nothing writes <rpc> again
# Prints "xe_chain: blocks 0..<tip> ..." or, on a failure,
# "xe_chain: block <n>: <why>" and exits 1 without writing <out>.
#   xe_chain_store.py <store> <out> <rpc> [<g0>]
import importlib.util, os, sys

_spec = importlib.util.spec_from_file_location(
    "xe_chain_check", os.path.join(os.path.dirname(os.path.abspath(__file__)), "xe_chain_check.py"))
xc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(xc)


def items(b, s, n):
    """[(payload start, payload length, is a list)] of the RLP list at s, n"""
    out, i = [], s
    while i < s + n:
        ps, pn, lst = xc.rlp_item(b, i)
        out.append((ps, pn, lst))
        i = ps + pn
    return out


def header(blk):
    """(parent hash, state root, receipts root) of a block's RLP header: the
    Ethereum header inside Tempo's ([general gas limit, shared gas limit,
    timestamp millis, header, ...])"""
    s, _, lst = xc.rlp_item(blk, 0)
    if not lst:
        raise ValueError("block is not an RLP list")
    hs, hn, lst = xc.rlp_item(blk, s)
    if not lst:
        raise ValueError("block's header is not a list")
    h = items(blk, hs, hn)
    if len(h) < 4 or not h[3][2]:
        raise ValueError("Tempo header's fourth item is not a header")
    hs, hn = h[3][0], h[3][1]
    f, i = [], hs
    while i < hs + hn and len(f) < 6:
        ps, pn, _ = xc.rlp_item(blk, i)
        f.append(blk[ps:ps + pn])
        i = ps + pn
    if len(f) < 6 or any(len(f[k]) != 32 for k in (0, 3, 5)):
        raise ValueError("header has no parent hash, state root or receipts root")
    return f[0].hex(), f[3].hex(), f[5].hex()


def lines(path):
    out = {}
    if path and os.path.exists(path):
        for ln in open(path):
            f = ln.split()
            if len(f) >= 5:
                out[int(f[0])] = " ".join(f[:5]).lower()
    return out


def main(a):
    if len(a) < 3:
        print("usage: xe_chain_store.py <store> <out> <rpc> [<g0>]", file=sys.stderr)
        return 2
    st, out, rpc = a[0], a[1], a[2]
    g0 = lines(a[3] if len(a) > 3 else None)
    r = lines(rpc)

    def bad(n, why):
        print("xe_chain: block %s: %s" % (n, why))
        return 1

    if not r:
        return bad("-", "no line over RPC (%s): no tip" % rpc)
    tip = max(r)
    l0 = r.get(0) or g0.get(0)
    if l0 is None:
        return bad(0, "neither RPC (%s) nor the node's start (%s) gave block 0" % (rpc, a[3] if len(a) > 3 else "none"))
    if 0 in r and 0 in g0 and r[0] != g0[0]:
        return bad(0, "%s over RPC, %s at the node's start" % (r[0], g0[0]))
    held = sorted(n for n in r if n > 0)
    if held and held != list(range(held[0], tip + 1)):
        gap = next(n for n in range(held[0], tip + 1) if n not in r)
        return bad(gap, "missing over RPC above block %d it answered: not a ring's dropped prefix" % held[0])
    store = xc.read_store(st)
    body = [l0]
    prev = xc.hx(l0.split()[1])
    txs = 0
    for n in range(1, tip + 1):
        if n not in store:
            return bad(n, "not in the block store %s (the tip over RPC is %d)" % (st, tip))
        h, blk = store[n]
        try:
            ph, sr, rr = header(blk)
            k = xc.tx_count(blk)
        except (IndexError, ValueError) as e:
            return bad(n, "block does not decode (%s)" % e)
        if ph != prev:
            return bad(n, "parent 0x%s, block %d is 0x%s" % (ph, n - 1, prev))
        ln = "%d 0x%s 0x%s 0x%s %d" % (n, h, sr, rr, k)
        if n in r and r[n] != ln:
            return bad(n, "%s over RPC, %s in the block store" % (r[n], ln))
        body.append(ln)
        prev = h
        txs += k
    tmp = out + ".tmp"
    with open(tmp, "w") as f:
        f.write("\n".join(body) + "\n")
    os.replace(tmp, out)
    lo = held[0] if held else tip + 1
    drop = "none dropped" if lo <= 1 else "blocks %s..%d dropped by its ring" % ("0" if 0 not in r else "1", lo - 1)
    print("xe_chain: blocks 0..%d (%d transactions) from the block store %s: parents linked, %d blocks matched over RPC (%s), tip 0x%s"
          % (tip, txs, st, len(r), drop, prev))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
