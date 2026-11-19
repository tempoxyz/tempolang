#!/usr/bin/env python3
# tuner tempo-spec State .tst.json -> tl-exec line protocol (cases.proto, meta.jsonl, skipped.jsonl).
# usage: tst2proto.py <outdir> <file.tst.json>...  (FORKSET=ends|all, MAXFORK, DEVGEN). Needs coincurve, pycryptodome.
import sys, json, os
import coincurve
class _R:
    @staticmethod
    def decode(b):
        def item(b, i):
            p = b[i]
            if p < 0x80: return b[i:i+1], i+1
            if p <= 0xb7: n = p-0x80; return b[i+1:i+1+n], i+1+n
            if p <= 0xbf:
                ll = p-0xb7; n = int.from_bytes(b[i+1:i+1+ll],'big'); s = i+1+ll; return b[s:s+n], s+n
            if p <= 0xf7: n = p-0xc0; s = i+1
            else:
                ll = p-0xf7; n = int.from_bytes(b[i+1:i+1+ll],'big'); s = i+1+ll
            out = []; j = s
            while j < s+n:
                x, j = item(b, j); out.append(x)
            return out, s+n
        return item(b, 0)[0]
    @staticmethod
    def encode(x):
        def ln(n, off):
            if n < 56: return bytes([off+n])
            nb = n.to_bytes((n.bit_length()+7)//8,'big'); return bytes([off+55+len(nb)]) + nb
        if isinstance(x, (bytes, bytearray)):
            x = bytes(x)
            if len(x) == 1 and x[0] < 0x80: return x
            return ln(len(x), 0x80) + x
        if isinstance(x, int):
            return _R.encode(x.to_bytes((x.bit_length()+7)//8,'big') if x else b'')
        body = b''.join(_R.encode(y) for y in x)
        return ln(len(body), 0xc0) + body
rlp = _R
from Crypto.Hash import keccak
MAXF = int(os.environ.get("MAXFORK", "15"))
FORKS = ["T%d" % i for i in range(MAXF + 1)]
FI = {f: i for i, f in enumerate(FORKS)}
def k256(b):
    h = keccak.new(digest_bits=256); h.update(b); return h.digest()
def i_(b): return int.from_bytes(b, 'big') if b else 0
def recover(msg, recid, r, s):
    sig = r.to_bytes(32, 'big') + s.to_bytes(32, 'big') + bytes([recid])
    pk = coincurve.PublicKey.from_signature_and_message(sig, msg, hasher=None)
    return k256(pk.format(compressed=False)[1:])[12:]
def h(b): return "0x" + b.hex() if b else "-"
def hx(n): return hex(n)
def decode_tx(raw, chain):
    L = []
    t = raw[0]
    def cidmap(c): return 1 if c == chain else (c if c != 1 else 0xdead)
    if t >= 0xc0:
        nonce, gp, gas, to, value, data, v, r, s = rlp.decode(raw)
        v = i_(v)
        if v >= 35:
            cid = (v - 35) // 2; rec = (v - 35) % 2
            msg = k256(rlp.encode([nonce, gp, gas, to, value, data, cid, 0, 0]))
        else:
            cid = None; rec = v - 27
            msg = k256(rlp.encode([nonce, gp, gas, to, value, data]))
        frm = recover(msg, rec, i_(r), i_(s))
        L += ["tx type 0x0", f"tx gasprice {hx(i_(gp))}"]
        if cid is not None: L.append(f"tx chainid {hx(cidmap(cid))}")
        acc = []; auth = []; blobs = []; ty = 0
    else:
        ty = t
        f = rlp.decode(raw[1:])
        if t not in (1, 2, 3, 4): raise ValueError(f"tx type {t:#x} not in line protocol")
        sig = f[-3:]; body = f[:-3]
        frm = recover(k256(bytes([t]) + rlp.encode(body)), i_(sig[0]), i_(sig[1]), i_(sig[2]))
        cid = i_(body[0])
        L.append(f"tx type {hx(t)}")
        if t != 3: L.append(f"tx chainid {hx(cidmap(cid))}")
        elif cid != chain: raise ValueError("blob tx chain id mismatch")
        auth = []; blobs = []
        if t == 1:
            _, nonce, gp, gas, to, value, data, acc = body; L.append(f"tx gasprice {hx(i_(gp))}")
        elif t == 2:
            _, nonce, mp, mf, gas, to, value, data, acc = body; L += [f"tx maxprio {hx(i_(mp))}", f"tx maxfee {hx(i_(mf))}"]
        elif t == 3:
            _, nonce, mp, mf, gas, to, value, data, acc, mbf, blobs = body
            L += [f"tx maxprio {hx(i_(mp))}", f"tx maxfee {hx(i_(mf))}", f"tx maxblobfee {hx(i_(mbf))}"]
        else:
            _, nonce, mp, mf, gas, to, value, data, acc, auth = body; L += [f"tx maxprio {hx(i_(mp))}", f"tx maxfee {hx(i_(mf))}"]
    L += [f"tx from 0x{frm.hex()}", f"tx to {h(to)}", f"tx value {hx(i_(value))}", f"tx gas {hx(i_(gas))}",
          f"tx nonce {hx(i_(nonce))}", f"tx data {h(data)}"]
    for a, keys in acc:
        L.append(f"tx access 0x{a.hex()}")
        for k in keys: L.append(f"tx key 0x{k.hex()}")
    for b in blobs: L.append(f"tx blob 0x{b.hex()}")
    for a in auth:
        ac, aa, an, ay, ar, as_ = a
        L.append(f"tx auth {hx(cidmap(i_(ac)) if i_(ac) else 0)} 0x{aa.hex()} {hx(i_(an))} {hx(i_(ay))} {hx(i_(ar))} {hx(i_(as_))}")
    return L, {"from": "0x" + frm.hex(), "type": ty}
def forks_of(expect, mode):
    out = []; seen = set()
    for e in expect:
        a = FI.get(e["forks"]["from"]); b = e["forks"]["to"]
        b = FI.get(b, len(FORKS) - 1) if b else len(FORKS) - 1
        if a is None: continue
        idx = range(a, b + 1) if mode == "all" else sorted({a, b})
        for i in idx:
            if i not in seen: seen.add(i); out.append((FORKS[i], e))
    return out
GEN = {k.lower() if k.startswith("0x") else "0x"+k.lower(): v for k, v in json.load(open(os.environ.get("DEVGEN", "/data/pbt/tempo/crates/chainspec/src/genesis/dev.json")))["alloc"].items()}
def num(x): return int(x, 16) if isinstance(x, str) else int(x)
def main():
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    mode = os.environ.get("FORKSET", "ends")
    P = open(f"{out}/cases.proto", "w"); M = open(f"{out}/meta.jsonl", "w"); S = open(f"{out}/skipped.jsonl", "w")
    for path in sys.argv[2:]:
        d = json.load(open(path))
        if "input" not in d:
            # a corpus-json export (<id>.json = TempoHarnessInput, <id>.ref.json beside it with the reference fork)
            rp = path[:-5] + ".ref.json"
            rf = json.load(open(rp)) if os.path.exists(rp) else {}
            d = {"name": os.path.basename(path)[:-5], "input": d, "expect": [], "source": {"kind": "export"}, "_fork": rf.get("fork")}
        s = d["input"].get("State")
        if not s: continue
        name = d["name"].replace(" ", "_")
        raw = bytes.fromhex(s["tx"][2:]); chain = s["chain_spec"]["chain_id"]
        if d["source"]["kind"] == "eest" and os.environ.get("EEST") != "1":
            S.write(json.dumps({"name": name, "path": path, "why": "eest profile not modelled (EEST=1 runs it on dev genesis + funded sender)"}) + "\n"); continue
        try:
            txl, info = decode_tx(raw, chain)
        except Exception as e:
            S.write(json.dumps({"name": name, "path": path, "why": str(e)[:200]}) + "\n"); continue
        bc = s["block_context"]; pre = dict(GEN); pre.update({k.lower(): v for k, v in s["pre_state"]["accounts"].items()})
        head = []
        for a, acc in sorted(pre.items()):
            code = acc.get("code", "0x") or "0x"
            if num(acc.get('balance','0x0'))==0 and num(acc.get('nonce',0))==0 and (acc.get('code','0x') or '0x')=='0x' and all(num(v)==0 for v in acc.get('storage',{}).values()): continue
            head.append(f"acct {a} {hx(num(acc.get('nonce', 0)))} {acc.get('balance', '0x0')} {code if code != '0x' else '-'}")
            for k, v in sorted(acc.get("storage", {}).items()):
                if num(v) != 0: head.append(f"slot {a} {k} {v}")
        if d["source"]["kind"] == "eest":
            # tempo's eest profile funds the sender's fee token; here: pathUSD balances[sender] (slot 9)
            snd = bytes.fromhex(info["from"][2:]).rjust(32, b"\0")
            head.append("slot 0x20c0000000000000000000000000000000000000 0x" + k256(snd + (9).to_bytes(32, "big")).hex() + " 0xffffffffffffffffffffffffffffffff")
        env = [f"env coinbase {bc['beneficiary']}", f"env number {hx(num(bc['block_number']))}", f"env timestamp {hx(num(bc['timestamp']))}",
               f"env gaslimit {hx(num(bc['gas_limit']))}", f"env basefee {hx(num(bc['basefee']))}"]
        fl = forks_of(d["expect"], mode)
        if d.get("_fork"): fl = [(d["_fork"], {})]
        if not d["expect"] and d["source"]["kind"] == "eest":
            # eest-tst documents carry no expect: run them on EESTFORKS (default Osaka and the newest T fork)
            fl = [(f, {}) for f in os.environ.get("EESTFORKS", "Osaka T15").split()]
        for fork, e in fl:
            label = f"{name}@{fork}"
            P.write(f"case {label}\nfork {fork}\n" + "\n".join(env) + "\n" + "\n".join(head) + "\n" + "\n".join(txl) + "\nrun\n")
            M.write(json.dumps({"label": label, "path": path, "kind": d["source"]["kind"], "expect": e, "info": info}) + "\n")
    P.close(); M.close(); S.close()
if __name__ == "__main__":
    main()
