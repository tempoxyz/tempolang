#!/usr/bin/env python3
"""Builds tempo_txs.txt from real Tempo transactions: one line per
secp256k1-signed transaction, "sighash r s parity sender". The signing hash,
parity, r and s come from the node lane's sighash driver
(~/pyramid-workspace/wt/node-tx/src-tl, drivers/node_sighash.tl) run over
replay vectors that carry "F <sender>" lines (the sender as the RPC's
'from'); each row is cross-checked with coincurve before it is written.
Keychain signatures (sender is the user address, not the recovered key)
and system transactions (r = s = 0) are left out.
usage: gen_tempo.py VECTORS.F DRIVER_OUT [...pairs] > tempo_txs.txt"""
import sys
import coincurve
from Crypto.Hash import keccak


def addr(pub):
    k = keccak.new(digest_bits=256)
    k.update(pub[1:])
    return k.hexdigest()[24:]


rows, seen = [], set()
args = sys.argv[1:]
for vf, df in zip(args[::2], args[1::2]):
    frm, last = {}, None
    for l in open(vf):
        p = l.split()
        if p and p[0] == "T":
            last = p[1]
        elif p and p[0] == "F" and last:
            frm[last] = p[1][2:].lower()
    for l in open(df):
        p = l.split()
        if len(p) != 8 or p[0] != "sighash" or p[4] != "0" or p[1] not in frm or p[1] in seen:
            continue
        sh, v, r, s = p[3][2:], int(p[5]), p[6][2:], p[7][2:]
        if int(r, 16) == 0 and int(s, 16) == 0:
            continue
        sig = bytes.fromhex(r.zfill(64)) + bytes.fromhex(s.zfill(64)) + bytes([v])
        got = addr(coincurve.PublicKey.from_signature_and_message(sig, bytes.fromhex(sh), hasher=None).format(compressed=False))
        assert got == frm[p[1]], (p[1], got, frm[p[1]])
        seen.add(p[1])
        rows.append("%s %s %s %d %s" % (sh, r.zfill(64), s.zfill(64), v, frm[p[1]]))
for row in rows:
    print(row)

