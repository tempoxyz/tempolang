#!/usr/bin/env python3
"""Chained differential runner: tempolang's fee build vs tl-evm-ref over
multi-step inputs (tuner Blockchain blocks, rift precompile sweeps) in the
tl-exec line protocol, which runs one tx per case.

Each chain is a prestate plus steps (env lines + tx lines). Step k runs on
both binaries from the same prestate: the reference's post-state of step k-1
(acct/slot dump; code restored from the prestate's code by code hash). So
every step is a like-for-like comparison; a divergence at step k is reported
at k and the chain keeps following the reference.

  tuner_chain.py sweep <rift-lowlevel dir> > plan.jsonl
  tuner_chain.py tst <fixture.tst.json>... > plan.jsonl   (Blockchain kind; needs coincurve)
  tuner_chain.py proto <cases.proto> > plan.jsonl   (tst2proto.py output: one step each)
  tuner_chain.py runproto <cases.proto> <outdir> <impl> <ref> [jobs]   (single-step, streamed)
  tuner_chain.py run <plan.jsonl> <outdir> <impl> <ref> [jobs]

run writes <outdir>/results.jsonl (one line per step: label, step, block,
same, diff kinds, impl/ref seconds of its shard) and summary.json.
Steps run in rounds (all chains' step k in one batch per shard), timed per shard.
"""
import sys, os, json, subprocess, glob
from Crypto.Hash import keccak
HERE = os.path.dirname(os.path.abspath(__file__))
def k256(b):
    h = keccak.new(digest_bits=256); h.update(b); return h.digest()
def num(x): return int(x, 16) if isinstance(x, str) and x.startswith('0x') else int(x)

DEVGEN = os.environ.get("DEVGEN", "/data/pbt/tempo/crates/chainspec/src/genesis/dev.json")
def dev_pre():
    g = json.load(open(DEVGEN))["alloc"]
    return {(k.lower() if k.startswith("0x") else "0x" + k.lower()): v for k, v in g.items()}

def pre_lines(pre):
    L = []
    for a, acc in sorted(pre.items()):
        code = acc.get("code", "0x") or "0x"
        st = {k: v for k, v in acc.get("storage", {}).items() if num(v) != 0}
        if num(acc.get('balance', '0x0')) == 0 and num(acc.get('nonce', 0)) == 0 and code == '0x' and not st: continue
        L.append(f"acct {a} {hex(num(acc.get('nonce', 0)))} {hex(num(acc.get('balance', '0x0')))} {code if code != '0x' else '-'}")
        for k, v in sorted(st.items()): L.append(f"slot {a} {k} {v}")
    return L

PROXY = 0xC0DE000000000000000000000000000000000000
def proxy_code(to, static):
    # calldatacopy(0,0,cds); (static)call(gas, to, [0,] 0, cds, 0, 0); returndatacopy(0,0,rds); return or revert
    t = bytes.fromhex(to[2:].rjust(40, '0'))
    c = bytes.fromhex("3660006000375f5f36") + (b"" if static else bytes.fromhex("5f")) + b"\x5f\x73" + t + b"\x5a" + (b"\xfa" if static else b"\xf1")
    d = len(c) + 10
    c += bytes.fromhex("3d5f5f3e") + bytes([0x60, d, 0x57, 0x3d, 0x5f, 0xfd, 0x5b, 0x3d, 0x5f, 0xf3])
    return c
def sweep_plan(d):
    for f in sorted(glob.glob(os.path.join(d, "precompile-abi-sweep__*.json"))):
        if f.endswith(".ref.json"): continue
        x = json.load(open(f)); inp = x["input"]
        pre = {}; steps = []
        for i, c in enumerate(inp["calls"]):
            to = c["to"]
            if c["mode"] != "direct":
                pa = "0x%040x" % (PROXY + i)
                pre[pa] = {"code": "0x" + proxy_code(to, c["mode"] == "proxy_static").hex(), "nonce": 1, "balance": "0x0"}
                to = pa
            steps.append({"block": 1, "env": ["env coinbase 0x0000000000000000000000000000000000000000", "env number 0x1",
                          "env timestamp 0x6a203360", "env gaslimit 0x1c9c380", "env basefee 0x0"],
                          "tx": ["tx type 0x2", "tx chainid 0x1", "tx maxprio 0x0", "tx maxfee 0x0", f"tx from {c['caller']}",
                                 f"tx to {to}", "tx value 0x0", f"tx gas {hex(min(c['gas'] + 1000000, 29000000))}",
                                 "tx nonce @", f"tx data {c['input'] if c['input'] not in ('0x', '') else '-'}"]})
        print(json.dumps({"label": x["group"] + "/" + x["id"], "fork": inp["fork"], "pre_extra": pre, "devgen": True, "steps": steps}))

def tst_plan(paths):
    sys.argv = [sys.argv[0]]
    import importlib.util
    spec = importlib.util.spec_from_file_location("tst2proto", os.path.join(HERE, "tst2proto.py"))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    for path in paths:
        d = json.load(open(path)); b = d["input"].get("Blockchain")
        if not b: continue
        chain = b["chain_spec"]["chain_id"]
        ps = b["pre_state"]
        if "Genesis" not in ps:
            print(json.dumps({"label": d["name"], "skip": "pre_state " + list(ps)[0]})); continue
        steps = []; bad = None
        for bi, blk in enumerate(b["blocks"]):
            hd = blk["header"]
            if "Context" not in hd: bad = "Rlp header"; break
            c = hd["Context"]
            env = [f"env coinbase {c['beneficiary']}", f"env number {hex(num(c['block_number']))}", f"env timestamp {hex(num(c['timestamp']))}",
                   f"env gaslimit {hex(num(c['gas_limit']))}", f"env basefee {hex(num(c['basefee']))}"]
            for raw in blk["txs"]:
                try:
                    txl, info = m.decode_tx(bytes.fromhex(raw[2:]), chain)
                except Exception as e:
                    steps.append({"block": bi + 1, "env": env, "skip": "tx " + str(e)[:80]}); continue
                steps.append({"block": bi + 1, "env": env, "tx": txl})
        if bad: print(json.dumps({"label": d["name"], "skip": bad})); continue
        for fork, e in m.forks_of(d["expect"], os.environ.get("FORKSET", "ends")):
            print(json.dumps({"label": d["name"] + "@" + fork, "fork": fork, "pre_extra": {k.lower(): v for k, v in ps["Genesis"]["accounts"].items()},
                              "devgen": True, "steps": steps, "expect": e}))

def proto_plan(path):
    # single-step chains from a tst2proto.py cases.proto
    cur = None
    for ln in open(path):
        ln = ln.rstrip("\n")
        if ln.startswith("case "):
            if cur: print(json.dumps(cur))
            cur = {"label": ln[5:], "fork": None, "pre_lines": [], "steps": [{"block": 1, "env": [], "tx": []}]}
        elif ln.startswith("fork "): cur["fork"] = ln[5:]
        elif ln.startswith("env "): cur["steps"][0]["env"].append(ln)
        elif ln.startswith(("acct ", "slot ")): cur["pre_lines"].append(ln)
        elif ln.startswith("tx "): cur["steps"][0]["tx"].append(ln)
    if cur: print(json.dumps(cur))

def parse_out(text):
    res = {}; cur = None
    for ln in text.splitlines():
        if ln.startswith("case "): cur = ln[5:]; res[cur] = []
        elif cur is not None: res[cur].append(ln)
    return res
EMPTY = "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"
def state_from_dump(lines, codes):
    out = []; unknown = False
    for ln in lines:
        w = ln.split()
        if w[0] == "acct":
            ch = w[4] if len(w) > 4 else "-"
            if ch in ("-", EMPTY): code = "-"
            elif ch in codes: code = codes[ch]
            else: code = "-"; unknown = True
            bal = int(w[3], 16) if w[3].startswith("0x") else int(w[3])
            out.append(f"acct 0x{w[1]} {hex(int(w[2]))} {hex(bal)} {code}")
        elif w[0] == "slot":
            out.append(f"slot 0x{w[1]} 0x{w[2]} 0x{w[3]}")
    return out, unknown
def nonce_of(state, addr):
    a = addr.lower()
    for ln in state:
        w = ln.split()
        if w[0] == "acct" and w[1].lower() == a: return w[2]
    return "0x0"
def kinds(a, b):
    return sorted({(ln.split() or ["?"])[0] for ln in set(a) ^ set(b)})

SH = r'''one() { s=$1; b=$(dirname $s)/$(basename $s .proto); [ -f $b.done ] && return 0
s0=$(date +%s.%N); timeout 900 nice -n 19 "$IMPL" run < $s > $b.tl 2> $b.tlerr; echo $? > $b.tlrc; s1=$(date +%s.%N)
timeout 900 nice -n 19 "$REF" < $b.refproto > $b.ref 2> $b.referr; echo $? > $b.refrc; s2=$(date +%s.%N)
echo "$s0 $s1 $s2" > $b.time; touch $b.done; }
export -f one; ls "$RD"/s*.proto | xargs -P "$JOBS" -n 1 bash -c 'one "$1"' _'''

def run(plan, outdir, impl, ref, jobs):
    os.makedirs(outdir, exist_ok=True)
    chains = [json.loads(l) for l in open(plan)]
    dev = dev_pre()
    R = open(os.path.join(outdir, "results.jsonl"), "w")
    st = {}; codes = {}; live = []
    summ = {"chains": len(chains), "steps": 0, "same": 0, "diff": 0, "skipped": 0, "chain_skipped": 0, "chain_code_unknown": 0, "rounds": []}
    for i, c in enumerate(chains):
        if "skip" in c:
            R.write(json.dumps({"label": c["label"], "skip": c["skip"]}) + "\n"); summ["chain_skipped"] += 1; continue
        if "pre_lines" in c: st[i] = c["pre_lines"]
        else:
            pre = dict(dev) if c.get("devgen") else {}
            pre.update(c.get("pre_extra", {}))
            st[i] = pre_lines(pre)
        for ln in st[i]:
            w = ln.split()
            if w[0] == "acct" and w[4] != "-": codes[k256(bytes.fromhex(w[4][2:])).hex()] = w[4]
        live.append(i)
    k = 0
    while live:
        cases = []; meta = {}; nxt = []
        for i in live:
            c = chains[i]
            if k >= len(c["steps"]): continue
            s = c["steps"][k]; nxt.append(i)
            if "skip" in s:
                R.write(json.dumps({"label": c["label"], "step": k, "block": s["block"], "skip": s["skip"]}) + "\n"); summ["skipped"] += 1; continue
            tx = []
            for t in s["tx"]:
                if t == "tx nonce @":
                    frm = [x for x in s["tx"] if x.startswith("tx from ")][0].split()[2]
                    t = "tx nonce " + nonce_of(st[i], frm)
                tx.append(t)
            lab = f"{c['label']}#{k}"
            meta[lab] = (i, s["block"])
            cases.append(f"case {lab}\nfork {c['fork']}\n" + "\n".join(s["env"]) + "\n" + "\n".join(st[i]) + "\n" + "\n".join(tx) + "\nrun\n")
        live = nxt
        if not cases: k += 1; continue
        rd = os.path.join(outdir, f"r{k:03d}"); os.makedirs(rd, exist_ok=True)
        n = int(os.environ.get("SHARD", "25")); shards = [cases[j:j + n] for j in range(0, len(cases), n)]
        for j, sh in enumerate(shards):
            fn = f"{rd}/s{j:05d}.proto"
            if os.path.exists(fn): continue
            raw = "".join(sh)
            open(fn[:-6] + ".refproto", "w").write(raw)   # tl-evm-ref derives the channel context itself
            if os.environ.get("CHCTX", "1") != "0":
                raw = subprocess.run([sys.executable, os.path.join(HERE, "chctx.py")], input=raw, capture_output=True, text=True).stdout
            open(fn, "w").write(raw)
        subprocess.run(["bash", "-c", SH], env=dict(os.environ, IMPL=impl, REF=ref, RD=rd, JOBS=str(jobs)))
        rinfo = {"round": k, "cases": len(cases), "impl_s": 0.0, "ref_s": 0.0, "max_shard_impl_s": 0.0, "max_shard_ratio": 0.0}
        for j in range(len(shards)):
            b = f"{rd}/s{j:05d}"
            t0, t1, t2 = map(float, open(b + ".time").read().split())
            ti, tr = t1 - t0, t2 - t1
            rinfo["impl_s"] += ti; rinfo["ref_s"] += tr; rinfo["max_shard_impl_s"] = max(rinfo["max_shard_impl_s"], ti)
            rinfo["max_shard_ratio"] = max(rinfo["max_shard_ratio"], ti / max(tr, 1e-3))
            oi = parse_out(open(b + ".tl").read()); orf = parse_out(open(b + ".ref").read())
            labs = [ln[5:].strip() for ln in open(b + ".proto") if ln.startswith("case ")]
            for lab in labs:
                i, blk = meta[lab]
                a = oi.get(lab); r_ = orf.get(lab)
                rec = {"label": chains[i]["label"], "step": k, "block": blk, "shard": b, "impl_shard_s": round(ti, 3), "ref_shard_s": round(tr, 3), "n_shard": len(labs)}
                if r_ is None:
                    rec["ref_missing"] = True; summ["skipped"] += 1
                    live = [x for x in live if x != i]
                else:
                    summ["steps"] += 1
                    if a == r_: rec["same"] = True; summ["same"] += 1
                    else:
                        rec["same"] = False; rec["kinds"] = kinds(a or ["impl-missing"], r_); summ["diff"] += 1
                        rec["impl_head"] = [x for x in (a or []) if x.startswith(("status", "gas ", "out", "logs"))]
                        rec["ref_head"] = [x for x in r_ if x.startswith(("status", "gas ", "out", "logs"))]
                    new, unk = state_from_dump([x for x in r_ if x.startswith(("acct", "slot"))], codes)
                    if unk:
                        rec["chain_code_unknown"] = True; summ["chain_code_unknown"] += 1
                        live = [x for x in live if x != i]
                    st[i] = new
                R.write(json.dumps(rec) + "\n")
        R.flush()
        summ["rounds"].append(rinfo)
        k += 1
    json.dump(summ, open(os.path.join(outdir, "summary.json"), "w"), indent=1)
    print(json.dumps(summ))

def runproto(path, outdir, impl, ref, jobs):
    # single-step cases straight from a (large) cases.proto, streamed into shards
    os.makedirs(outdir, exist_ok=True)
    n = int(os.environ.get("SHARD", "25")); j = 0; buf = []; cnt = 0
    def emit():
        nonlocal j, buf
        fn = f"{outdir}/s{j:05d}.proto"
        if not os.path.exists(fn):
            raw = "".join(buf)
            open(fn[:-6] + ".refproto", "w").write(raw)
            if os.environ.get("CHCTX", "1") != "0":
                raw = subprocess.run([sys.executable, os.path.join(HERE, "chctx.py")], input=raw, capture_output=True, text=True).stdout
            open(fn, "w").write(raw)
        j += 1; buf = []
    cur = []
    for ln in open(path):
        if ln.startswith("case ") and cur:
            buf.append("".join(cur)); cur = []; cnt += 1
            if len(buf) == n: emit()
        cur.append(ln)
    if cur: buf.append("".join(cur)); cnt += 1
    if buf: emit()
    subprocess.run(["bash", "-c", SH], env=dict(os.environ, IMPL=impl, REF=ref, RD=outdir, JOBS=str(jobs)))
    R = open(os.path.join(outdir, "results.jsonl"), "w")
    summ = {"cases": cnt, "same": 0, "diff": 0, "ref_missing": 0, "impl_s": 0.0, "ref_s": 0.0, "max_shard_impl_s": 0.0, "max_shard_ratio": 0.0}
    for k in range(j):
        b = f"{outdir}/s{k:05d}"
        t0, t1, t2 = map(float, open(b + ".time").read().split())
        ti, tr = t1 - t0, t2 - t1
        summ["impl_s"] += ti; summ["ref_s"] += tr; summ["max_shard_impl_s"] = max(summ["max_shard_impl_s"], ti)
        summ["max_shard_ratio"] = max(summ["max_shard_ratio"], ti / max(tr, 1e-3))
        oi = parse_out(open(b + ".tl").read()); orf = parse_out(open(b + ".ref").read())
        for ln in open(b + ".refproto"):
            if not ln.startswith("case "): continue
            lab = ln[5:].strip(); a = oi.get(lab); r_ = orf.get(lab)
            rec = {"label": lab, "shard": b, "impl_shard_s": round(ti, 3), "ref_shard_s": round(tr, 3)}
            if r_ is None: rec["ref_missing"] = True; summ["ref_missing"] += 1
            elif a == r_: rec["same"] = True; summ["same"] += 1
            else:
                rec["same"] = False; rec["kinds"] = kinds(a or ["impl-missing"], r_); summ["diff"] += 1
                rec["impl_head"] = [x for x in (a or []) if x.startswith(("status", "gas ", "out", "logs"))]
                rec["ref_head"] = [x for x in r_ if x.startswith(("status", "gas ", "out", "logs"))]
            R.write(json.dumps(rec) + "\n")
    json.dump(summ, open(os.path.join(outdir, "summary.json"), "w"), indent=1)
    print(json.dumps(summ))

if __name__ == "__main__":
    if sys.argv[1] == "sweep": sweep_plan(sys.argv[2])
    elif sys.argv[1] == "tst": tst_plan(sys.argv[2:])
    elif sys.argv[1] == "proto": proto_plan(sys.argv[2])
    elif sys.argv[1] == "runproto": runproto(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6]) if len(sys.argv) > 6 else 3)
    elif sys.argv[1] == "run": run(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6]) if len(sys.argv) > 6 else 3)
