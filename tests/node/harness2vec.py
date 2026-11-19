#!/usr/bin/env python3
"""TempoHarnessInput (serde JSON, tempo_fuzz_types) Blockchain inputs -> the
node import driver's prestate vectors (tests/node/build_import.sh; the
B/T/A/S/R lines of src-tl/node/fetch.sh), and a timed runner over them.

  harness2vec.py vec <input.json>            vector on stdout
  harness2vec.py run <dir> <import-bin> <out.jsonl> [jobs] [ids-file]
      every <dir>/<id>.json (with <id>.ref.json beside it), one process per
      input, wall time around the import; out.jsonl has per input: id,
      impl result (blocks, matched, rejections), ref accepted/error,
      impl_ms, ref_ms, ratio, verdict.

Inputs it converts: PreState::Exact (the prestate the block reads, as the
history corpora carry) with Rlp headers, and Genesis pre-states with Rlp
headers (block 0 parent from the chain's genesis is not modelled: those
blocks are checked unlinked). Context headers have no RLP to import and are
reported as such (the line-protocol path, tests/evm/tuner_chain.py, runs them).
"""
import sys, os, json, subprocess, time
from concurrent.futures import ThreadPoolExecutor
from Crypto.Hash import keccak
def k256(b):
    h = keccak.new(digest_bits=256); h.update(b); return h.digest()
def ib(v): return b"" if v == 0 else v.to_bytes((v.bit_length() + 7) // 8, "big")
def enc_len(n, off): return bytes([off + n]) if n < 56 else bytes([off + 55 + len(ib(n))]) + ib(n)
def rlp_str(x): return x if len(x) == 1 and x[0] < 0x80 else enc_len(len(x), 0x80) + x
def rlp_list_raw(items): p = b"".join(items); return enc_len(len(p), 0xc0) + p
def hx(s): s = s[2:] if s.startswith("0x") else s; return bytes.fromhex(s if len(s) % 2 == 0 else "0" + s)
def num(x): return int(x, 16) if isinstance(x, str) and x.startswith("0x") else int(x)

# node ordinal 1 = T0 .. (import.tl HF_N - 1 = T15)
ORD = {f"T{i}": None for i in range(16)}
FORKS = ["T0", "T1", "T1A", "T1B", "T1C", "T2", "T3", "T4", "T5", "T6", "T7", "T8", "T9", "T10", "T11", "T12", "T13", "T14", "T15"]

class Skip(Exception): pass

def vec(d, ordmap):
    b = d.get("Blockchain")
    if b is None: raise Skip("kind " + list(d)[0])
    cs = b["chain_spec"]; out = [f"C {cs['chain_id']}"]
    for name, ts in cs.get("hardforks", {}).items():
        if name in ordmap: out.append(f"V {ordmap[name]} {num(ts)}")
    ps = b["pre_state"]
    if "Exact" in ps: accts = ps["Exact"]["state"]["accounts"]; bh = ps["Exact"].get("block_hashes", {})
    elif "Genesis" in ps: accts = ps["Genesis"]["accounts"]; bh = {}
    else: raise Skip("pre_state " + list(ps)[0])
    for blk in b["blocks"]:
        if "Rlp" not in blk["header"]: raise Skip("header " + list(blk["header"])[0])
        hr = hx(blk["header"]["Rlp"])
        h = k256(hr)
        # header number: 9th field
        i = 0
        def item(bb, i):
            p = bb[i]
            if p < 0x80: return i, i + 1
            if p < 0xb8: return i + 1, i + 1 + p - 0x80
            if p < 0xc0: l = p - 0xb7; n = int.from_bytes(bb[i + 1:i + 1 + l], "big"); return i + 1 + l, i + 1 + l + n
            if p < 0xf8: return i + 1, i + 1 + p - 0xc0
            l = p - 0xf7; n = int.from_bytes(bb[i + 1:i + 1 + l], "big"); return i + 1 + l, i + 1 + l + n
        def fields(bb, s, e):
            f = []; i = s
            while i < e:
                s2, e2 = item(bb, i); f.append((i, s2, e2)); i = e2
            return f
        s, e = item(hr, 0); f = fields(hr, s, e)
        # TempoHeader: [general_gas_limit, shared_gas_limit, timestamp_millis_part, inner (Ethereum) header]
        lists = [x for x in f if hr[x[0]] >= 0xc0]
        if len(f) < 9 and lists: f = fields(hr, lists[0][1], lists[0][2])
        number = int.from_bytes(hr[f[8][1]:f[8][2]], "big")
        txs = [hx(t) for t in blk["txs"]]
        out.append(f"B {number} {h.hex()} {len(txs)}")
        for t in txs: out.append("T " + k256(t if t[0] < 0x80 else t).hex())
        for a, acc in sorted(accts.items()):
            code = acc.get("code") or "0x"
            out.append(f"A {a} {num(acc.get('balance', '0x0')):064x} {num(acc.get('nonce', 0))} {code if code != '0x' else '0x'}")
            for k, v in sorted(acc.get("storage", {}).items()):
                out.append(f"S {a} {num(k):064x} {num(v):064x}")
        for n_, hh in sorted(bh.items(), key=lambda x: num(x[0])):
            out.append(f"F {hh[2:] if hh.startswith('0x') else hh}")
        raw = rlp_list_raw([hr, rlp_list_raw([rlp_str(t) if t[0] < 0x80 else t for t in txs]), b"\xc0", b"\xc0"])
        out.append("R " + raw.hex())
        accts = {}   # later blocks: the import carries state (Exact inputs here are one block each)
    return "\n".join(out) + "\n"



# ---- synthetic blocks: State inputs and Context headers -------------------
# The import checks a block against its header, so a block the input gives
# only as a context (State: one tx; Blockchain: Context headers) gets a header
# built here: an RLP TempoHeader whose transactions root is the txs' and whose
# receipts root, bloom and gas used are the REFERENCE's (<id>.ref.json
# outcome.txs). The import's matched/receipts_ok then means tempolang produced
# the reference's receipts (status, cumulative gas, logs) for every tx; a
# mismatch is reported with the import's gas sum. No parent: blocks are
# checked unlinked (the first) or linked to the previous synthetic block.
def nib(b): return [x for c in b for x in (c >> 4, c & 15)]
def hp(n, leaf):
    f = 2 if leaf else 0
    if len(n) % 2: return bytes([(f + 1) << 4 | n[0]]) + bytes(n[i] << 4 | n[i + 1] for i in range(1, len(n), 2))
    return bytes([f << 4]) + bytes(n[i] << 4 | n[i + 1] for i in range(0, len(n), 2))
def node_ref(enc): return enc if len(enc) < 32 else rlp_str(k256(enc))
def trie(items):
    # items: list of (nibbles, value bytes); returns the encoded node
    if not items: return b"\x80"
    if len(items) == 1:
        k, v = items[0]; return rlp_list_raw([rlp_str(hp(k, True)), rlp_str(v)])
    pre = 0
    while all(len(k) > pre for k, _ in items) and len({k[pre] for k, _ in items}) == 1: pre += 1
    if pre:
        sub = trie([(k[pre:], v) for k, v in items])
        return rlp_list_raw([rlp_str(hp(items[0][0][:pre], False)), node_ref(sub)])
    br = [b"\x80"] * 17
    for i in range(16):
        g = [(k[1:], v) for k, v in items if k and k[0] == i]
        if g: br[i] = node_ref(trie(g))
    for k, v in items:
        if not k: br[16] = rlp_str(v)
    return rlp_list_raw(br)
def ordered_root(vals):
    return k256(trie(sorted([(nib(rlp_str(ib(i)) if i else b"\x80"), v) for i, v in enumerate(vals)], key=lambda x: x[0])))
def bloom_add(bl, x):
    h = k256(x)
    for i in (0, 2, 4):
        bit = ((h[i] << 8) | h[i + 1]) & 2047
        bl[255 - bit // 8] |= 1 << (bit % 8)
def receipt(txb, st, cum, logs):
    bl = bytearray(256); L = []
    for lg in logs:
        a = hx(lg["address"]); bloom_add(bl, a)
        ts = [hx(t) for t in lg["topics"]]
        for t in ts: bloom_add(bl, t)
        L.append(rlp_list_raw([rlp_str(a), rlp_list_raw([rlp_str(t) for t in ts]), rlp_str(hx(lg["data"]))]))
    body = rlp_list_raw([rlp_str(ib(1 if st == "success" else 0)), rlp_str(ib(cum)), rlp_str(bytes(bl)), rlp_list_raw(L)])
    ty = txb[0] if txb[0] < 0x80 else None
    return (bytes([ty]) + body if ty is not None else body), bl
TEMPLATE = None
def template():
    # inner header fields of a real TempoHeader (mainnet-cmin 1179655), as raw RLP items
    global TEMPLATE
    if TEMPLATE is None:
        p = os.environ.get("HDR_TEMPLATE", "/data/pbt/campaign-1119/corpus-json/mainnet-cmin/1179655.json")
        hr = hx(json.load(open(p))["Blockchain"]["blocks"][0]["header"]["Rlp"])
        TEMPLATE = hr
    return TEMPLATE
def rlp_items(bb, s, e):
    out = []; i = s
    while i < e:
        p = bb[i]
        if p < 0x80: s2, e2 = i, i + 1
        elif p < 0xb8: s2, e2 = i + 1, i + 1 + p - 0x80
        elif p < 0xc0: l = p - 0xb7; n = int.from_bytes(bb[i + 1:i + 1 + l], "big"); s2, e2 = i + 1 + l, i + 1 + l + n
        elif p < 0xf8: s2, e2 = i + 1, i + 1 + p - 0xc0
        else: l = p - 0xf7; n = int.from_bytes(bb[i + 1:i + 1 + l], "big"); s2, e2 = i + 1 + l, i + 1 + l + n
        out.append(bb[i:e2]); i = e2
    return out
def top(bb):
    p = bb[0]
    if p < 0xf8: return 1, len(bb)
    l = p - 0xf7; return 1 + l, len(bb)
def synth_header(ctx, parent, txs, rtx, hf_ord=None):
    t = template(); s, e = top(t); outer = rlp_items(t, s, e)
    inner_b = outer[3]; s2, e2 = top(inner_b); inner = rlp_items(inner_b, s2, e2)
    recs = []; bl = bytearray(256)
    for tb, r in zip(txs, rtx):
        rb, b2 = receipt(tb, r["status"], r["cumulative_gas_used"], r["logs"]); recs.append(rb)
        for i in range(256): bl[i] |= b2[i]
    gl = num(ctx["gas_limit"]); used = rtx[-1]["cumulative_gas_used"] if rtx else 0
    inner[0] = rlp_str(parent)
    inner[2] = rlp_str(hx(ctx["beneficiary"]))
    inner[4] = rlp_str(ordered_root(txs))
    inner[5] = rlp_str(ordered_root(recs))
    inner[6] = rlp_str(bytes(bl))
    inner[8] = rlp_str(ib(num(ctx["block_number"])))
    inner[9] = rlp_str(ib(gl)); inner[10] = rlp_str(ib(used)); inner[11] = rlp_str(ib(num(ctx["timestamp"])))
    inner[15] = rlp_str(ib(num(ctx["basefee"])))
    og = int.from_bytes(rlp_items(outer[0], 0, len(outer[0]))[0][1:] or b"\0", "big") if False else None
    # general / shared gas limits: the template's ratios to its gas limit
    tg = int.from_bytes(hx(t.hex())[0:0] or b"\0", "big")
    def val(x):
        if x[0] < 0x80: return x[0]
        if x[0] == 0x80: return 0
        return int.from_bytes(x[1:], "big")
    tgl = val(inner_b and rlp_items(inner_b, s2, e2)[9])
    gen = val(outer[0]) * gl // tgl; sh = val(outer[1]) * gl // tgl
    # TempoConsensus::validate_header: shared = gas_limit/10 (0 from T4), general = 30M from T1 else (gl-shared)/2
    if hf_ord is not None:
        sh = 0 if hf_ord >= 8 else gl // 10
        gen = 30_000_000 if hf_ord >= 2 else (gl - sh) // 2
    gen = int(os.environ.get("GENERAL_GAS", gen)); sh = int(os.environ.get("SHARED_GAS", sh))
    hdr = rlp_list_raw([rlp_str(ib(gen)), rlp_str(ib(sh)), rlp_str(ib(num(ctx.get("timestamp_millis_part", 0)))), rlp_list_raw(inner)])
    return hdr

def synth_vec(d, ref, ordmap):
    out = []
    if "State" in d:
        s = d["State"]; cs = s["chain_spec"]
        blocks = [{"ctx": s["block_context"], "txs": [s["tx"]]}]
        accts = dict(GEN_ALLOC()); accts.update({k.lower(): v for k, v in s["pre_state"].get("accounts", {}).items()})
    elif "Blockchain" in d:
        b = d["Blockchain"]; cs = b["chain_spec"]; ps = b["pre_state"]
        if "Genesis" not in ps: raise Skip("pre_state " + list(ps)[0])
        accts = dict(GEN_ALLOC()); accts.update({k.lower(): v for k, v in ps["Genesis"]["accounts"].items()})
        blocks = []
        for blk in b["blocks"]:
            if "Context" not in blk["header"]: raise Skip("mixed headers")
            blocks.append({"ctx": blk["header"]["Context"], "txs": blk["txs"]})
    else: raise Skip("kind " + list(d)[0])
    out.append(f"C {cs['chain_id']}")
    rf = (ref or {}).get("fork")
    if rf in ordmap:
        # the reference ran the input at its fork (the harness forces it): every fork up to it active from 0
        for name, k in ordmap.items(): out.append(f"V {k} {0 if k <= ordmap[rf] else "n"}")
    else:
        for name, ts in cs.get("hardforks", {}).items():
            if name in ordmap: out.append(f"V {ordmap[name]} {num(ts)}")
    o = (ref or {}).get("outcome") or {}
    rtx = o.get("txs") or []
    parent = b"\0" * 32
    for bi, blk in enumerate(blocks):
        txs = [hx(t) for t in blk["txs"]]
        mine = [r for r in rtx if r["block_index"] == bi]
        if len(mine) != len(txs):
            # the reference rejected (part of) this block: header from what it executed; tempolang must reject too
            mine = mine[:len(txs)]
        hdr = synth_header(blk["ctx"], parent, txs, mine, ordmap.get(rf))
        h = k256(hdr)
        out.append(f"B {num(blk['ctx']['block_number'])} {h.hex()} {len(txs)}")
        for t in txs: out.append("T " + k256(t).hex())
        if bi == 0:
            for a, acc in sorted(accts.items()):
                code = acc.get("code") or "0x"
                out.append(f"A {a} {num(acc.get('balance', '0x0')):064x} {num(acc.get('nonce', 0))} {code}")
                for k, v in sorted(acc.get("storage", {}).items()):
                    if num(v): out.append(f"S {a} {num(k):064x} {num(v):064x}")
        out.append("R " + rlp_list_raw([hdr, rlp_list_raw([rlp_str(t) if t[0] < 0x80 else t for t in txs]), b"\xc0", b"\xc0"]).hex())
        parent = h
    return "\n".join(out) + "\n"
_GEN = None
def GEN_ALLOC():
    global _GEN
    if _GEN is None:
        g = json.load(open(os.environ.get("DEVGEN", "/data/pbt/tempo/crates/chainspec/src/genesis/dev.json")))["alloc"]
        _GEN = {(k.lower() if k.startswith("0x") else "0x" + k.lower()): v for k, v in g.items()}
    return _GEN


def ordmap_from(root):
    # import.tl's hardfork ordinals, from src-tl/node/hardfork*.tl names when present, else T0..T15 order
    m = {}; k = 1
    for n in ["T0", "T1", "T1A", "T1B", "T1C", "T2", "T3", "T4", "T5", "T6", "T7", "T8", "T9", "T10", "T11", "T12", "T13", "T14", "T15"]:
        m[n] = k; k += 1
    return m

def parse(outp):
    # the import's summary: "blocks=.. executed=.. receipts_ok=..", "unavailable ..", "reject <n> <stage> <why>", "TXG <n> <gas> <r> [I <code>]"
    r = {"rejects": [], "txg": []}
    for ln in outp.splitlines():
        w = ln.split()
        if not w: continue
        if w[0].startswith("blocks="):
            for t in w: k, v = t.split("=", 1); r[k] = int(v)
        elif w[0] == "unavailable":
            r["unavailable"] = {k: int(v) for k, v in (t.split("=", 1) for t in w[1:])}
        elif w[0] == "reject": r["rejects"].append(" ".join(w[1:])[:160])
        elif w[0] == "TXG": r["txg"].append(" ".join(w[1:]))
    return r

def verdict(rec):
    # pass: every block executed with the reference's gas and receipts (state roots are unavailable for exact
    # prestates, and synthetic headers carry the reference's receipts root, not a state root)
    im = rec.get("impl") or {}; ra = rec.get("ref_accepted")
    if "skip" in rec or "error" in rec: return "not-run"
    if rec.get("rc") not in (0, None): return "crash"
    un = im.get("unavailable") or {}
    nb = im.get("blocks", 0)
    ok = nb > 0 and im.get("executed") == nb and im.get("gas_ok") == nb and im.get("receipts_ok") == nb and not im["rejects"]
    if ra is False:
        return "both-reject" if im["rejects"] else "impl-accepts-ref-rejects"
    if ok: return "pass"
    if un.get("exec") or un.get("sender") or un.get("state") or any("unavail" in x for x in im["rejects"]): return "unavailable"
    return "diff"

def run(d, binp, outp, jobs, ids=None):
    om = ordmap_from(None)
    if ids: names = [l.strip() for l in open(ids) if l.strip()]
    else: names = sorted(f[:-5] for f in os.listdir(d) if f.endswith(".json") and not f.endswith(".ref.json"))
    vd = outp + ".vec"; os.makedirs(vd, exist_ok=True)
    def one(n):
        try:
            return one_(n)
        except Exception as e:
            return {"id": n, "error": repr(e)[:300]}
    def one_(n):
        rec = {"id": n}
        ref = None
        try:
            ref = json.load(open(os.path.join(d, n + ".ref.json")))
            rec["ref_ms"] = ref.get("ref_ms"); rec["ref_ms_per_block"] = ref.get("ref_ms_per_block")
            o = ref.get("outcome") or {}
            rec["ref_accepted"] = o.get("accepted"); rec["ref_error"] = o.get("error"); rec["n_blocks"] = ref.get("n_blocks"); rec["n_txs"] = ref.get("n_txs")
            rec["ref_rejection"] = (ref.get("rejection") or "")[:200]
        except Exception as e:
            rec["ref_missing"] = str(e)[:100]
        inp = json.load(open(os.path.join(d, n + ".json")))
        try:
            v = vec(inp, om); rec["mode"] = "rlp"
        except Skip as e:
            try:
                v = synth_vec(inp, ref if "ref_missing" not in rec else None, om); rec["mode"] = "synth"
            except Skip as e2:
                rec["skip"] = str(e) + "; " + str(e2); rec["verdict"] = "not-run"; return rec
        vf = os.path.join(vd, n + ".vec"); open(vf, "w").write(v)
        t0 = time.time()
        p = subprocess.run(["nice", "-n", "19", "timeout", "300", binp], stdin=open(vf), capture_output=True, text=True)
        rec["impl_ms"] = (time.time() - t0) * 1000
        rec["rc"] = p.returncode
        rec["impl"] = parse(p.stdout); rec["stderr"] = p.stderr[-300:]
        if rec.get("ref_ms"): rec["ratio"] = rec["impl_ms"] / max(rec["ref_ms"], 0.01)
        rec["verdict"] = verdict(rec)
        return rec
    with ThreadPoolExecutor(jobs) as ex, open(outp, "w") as F:
        for rec in ex.map(one, names):
            F.write(json.dumps(rec) + "\n"); F.flush()

if __name__ == "__main__":
    if sys.argv[1] == "synth":
        rp = sys.argv[2][:-5] + ".ref.json"
        sys.stdout.write(synth_vec(json.load(open(sys.argv[2])), json.load(open(rp)) if os.path.exists(rp) else None, ordmap_from(None)))
    elif sys.argv[1] == "vec": sys.stdout.write(vec(json.load(open(sys.argv[2])), ordmap_from(None)))
    elif sys.argv[1] == "run": run(sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]) if len(sys.argv) > 5 else 3, sys.argv[6] if len(sys.argv) > 6 else None)
