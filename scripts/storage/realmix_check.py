#!/usr/bin/env python3
# PRESET=realmix's setup check (scripts/storage/load.sh): the setup's
# transactions all come from the dev genesis's pathUSD issuer (ADMIN, index 0 of
# txgen's mnemonic), 20 of them (scripts/storage/presets/realmix-setup.yml).
#   realmix_check.py nonce <url>          "<ADMIN's nonce> <head>" before the setup
#   realmix_check.py check <url> <n> <h>  waits (240 s) for ADMIN's nonce to reach
#                                         n + 20, then checks every ADMIN transaction
#                                         in blocks h+1.. succeeded (status 1), that
#                                         there are 20, and that the FeeAMM
#                                         (0xfeec...) holds >= 3,000,000 pathUSD;
#                                         prints one summary line, exit 1 otherwise
import json, sys, time, urllib.request

ADMIN = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
PATHUSD = "0x20c0000000000000000000000000000000000000"
FEEAMM = "0xfeec000000000000000000000000000000000000"
STEPS = 20
LIQUIDITY = 3 * 10**12


def rpc(url, method, params):
    req = urllib.request.Request(url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                 {"content-type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        out = json.load(r)
    if "error" in out:
        raise RuntimeError(f"{method}: {out['error']}")
    return out["result"]


def nonce(url):
    return int(rpc(url, "eth_getTransactionCount", [ADMIN, "latest"]), 16)


def main():
    cmd, url = sys.argv[1], sys.argv[2]
    if cmd == "nonce":
        print(nonce(url), int(rpc(url, "eth_blockNumber", []), 16))
        return 0
    n0, h0 = int(sys.argv[3]), int(sys.argv[4])
    end = time.time() + 240
    while nonce(url) < n0 + STEPS:
        if time.time() > end:
            print(f"realmix setup: issuer nonce {nonce(url)}, wanted {n0 + STEPS}")
            return 1
        time.sleep(0.5)
    head = int(rpc(url, "eth_blockNumber", []), 16)
    txs = []
    for b in range(h0 + 1, head + 1):
        blk = rpc(url, "eth_getBlockByNumber", [hex(b), True])
        txs += [t["hash"] for t in blk["transactions"] if isinstance(t, dict) and t.get("from", "").lower() == ADMIN]
    bad = [h for h in txs if int(rpc(url, "eth_getTransactionReceipt", [h])["status"], 16) != 1]
    data = "0x70a08231" + FEEAMM[2:].rjust(64, "0")
    amm = int(rpc(url, "eth_call", [{"to": PATHUSD, "data": data}, "latest"]), 16)
    ok = len(txs) == STEPS and not bad and amm >= LIQUIDITY
    print(f"{'ok' if ok else 'FAILED'}: {len(txs)} issuer transactions in blocks {h0 + 1}-{head}, {len(bad)} reverted; FeeAMM pathUSD {amm}")
    return 0 if ok else 1


sys.exit(main())
