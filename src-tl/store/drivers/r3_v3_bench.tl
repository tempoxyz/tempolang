// r3_v3_bench.tl: r3_bench's workload (store/drivers/r3_bench.tl) over disk3's
// real provider (store/v3_r3p.tl over a datadir v2) instead of r3_bench's
// virtual bloat, on the same keys and values reth's database holds in the
// head-to-head (scripts/engine/reth_h2h/sr-h2h gen), so both engines start
// from one state and their roots can be compared.
//
//   r3_v3_bench b PATH BLOAT [RING [WINDOW [HOLDERS [SEED [BUCKET [VERBOSE]]]]]]
//   r3_v3_bench r PATH R TXS BLOCKS WARM [RING [WINDOW [HOLDERS [FLUSH [SEED [PACE [AHK [PMODE [CHECK [TAIL [TAILHOT [WARMUP]]]]]]]]]]]]
//
// b (build): a fresh datadir v2 at PATH (v2_create; BUCKET: v2_config's
// leaves per bucket, 0: v2's default) holding r3_bench's state after its
// fill, with BLOAT real leaves in each of the 4 token tries and BLOAT / 4
// real accounts, as sr-h2h gen writes it: the nonce trie's ring (RING slots,
// ring[k32(2, r)] = k32(3, the fill's last i with i % RING == r)) and window
// (seen[k32(1, i)] = v32(i) for the fill's last WINDOW i), each token t's
// HOLDERS hot slots (k32(10 + t, h) = v32(h + 1)) and BLOAT leaves
// (k32(600 + t, j) = v32(j ^ (t << 40))), the six owners' accounts (nonce 1,
// balance 0, code hash k32(202, 0)) and the bloat accounts k32(500, j)
// (nonce 0, balance v32(j), no code). Keys are the hashed keys themselves
// (no preimages; an account's 20-byte address is its hashed key's first 20
// bytes, which nothing here reads). Each stream is staged in batches of
// contiguous keys: per range of its keys' top bits (one range when it has
// at most 3/4 of VB_CAP entries), a generation pass buckets the range's
// entries by the next 16 bits, then the buckets go out in key order with a
// commit (v2_commit) per VB_BATCH slots or VB_BATCHA accounts, so a commit
// writes new pages instead of rewriting earlier ones. Prints
// "r3_v3_bench gen ... root8=" (the root's first 8 bytes as a little-endian
// u64, as sr-h2h gen and r3_bench print it). Memory: two 1 GiB key arrays
// plus v2's tables.
//
// r (run): opens PATH (v2_open), starts R forked r3 workers over v3_r3p (each
// worker's view is the datadir as built: nothing is written to it, as
// reth's database stays at its fill between persistences, so no reader
// epochs are needed) and runs r3_bench's blocks from the fill's end: WARM
// unmeasured blocks (a cold start's reveals) then BLOCKS measured, each TXS
// transactions (an expiring-nonce insert, a ring update and a delete, 2.75
// token balance writes) and 3 fee writes, spread over PACE ms. With BLOAT 0
// and WARM 0 the roots are r3_bench's for the same arguments. PMODE:
// v3_r3p's v3p_pmode (the node's TL_D3_R3_PROV). CHECK 1 also stages every
// write into v2 and compares r3's root with v2_root_pending at every block
// (slow; validation). FLUSH, AHK, TAIL, TAILHOT as r3_bench's. WARMUP ms > 0:
// right after the start the workers warm the nonce trie (store/r3.tl
// r3_warm, as disk3 does after every r3 start) and the run waits for it, at
// most WARMUP ms (start_ms includes it). Prints per
// block "r3_v3_bench block= warm= writes= root_ms= cpu_us= reveals= root8="
// and a summary in r3_bench's keys (root_ms_med, p90, max, cpu_us_tx,
// hashes_tx, live_mib, root8) plus the start's and the warm blocks' ms and,
// over the measured blocks, the provider's: reveals per 1000 tx, ms in
// reveals and in the provider, page reads and answers (r3_wstat 6, 28..31).

const BT = 4;
const VB_CAP = 134217728;       // entries one range buckets (8 bytes each, two arrays)
const VB_CAPB = 1073741824;     // VB_CAP * 8
const VB_BATCH = 2097152;       // slots a commit
const VB_BATCHA = 196608;       // accounts a commit (store/v2.tl V2_SACAP is 262144)
const VB_SUB = 65536;           // buckets of a range (the 16 bits below its own)

var b_arg: [u8; 64];
var vb_path: [u8; 4096];
var b_seed: u64;
var vb_tok: [u8; 128];
var vb_non: [u8; 32];
var vb_fee: [u8; 32];
var vb_code: [u8; 32];
var vb_key: [u8; 32];
var vb_val: [u8; 32];
var vb_zero: [u8; 32];
var vb_root: [u8; 32];
var vb_root2: [u8; 32];
var vb_ts: [u8; 16];
var vb_nts: [u8; 16];
var vb_lat: [u64; 4096];
var vb_svw: [u64; 512];         // each worker's r3_wstat 0..31 at the first measured block
var vb_cnt: [u64; 65536];
var vb_a: u64;                  // VB_CAP entries: bucket << 40 | index
var vb_b: u64;                  // the same, placed by bucket
var vb_blk: u64;                // the build's commits so far
var vb_fail: u64;
var vb_check: u64;
var vb_staged: u64;             // CHECK: writes staged into v2

// Argument i (at most 60 bytes, through store/lines.tl's mv_argv) into
// b_arg; its length.
fn b_argv(i: u64) -> u64 {
    let n = mv_argv(i);
    let j = 0;
    while j < n && j < 60 fuel 60 {
        b_arg[j] = mv_arg[j];
        j = j + 1;
    }
    return n;
}

@trusted("the argv intrinsic: at most 4000 bytes of argument i into the 4096-byte vb_path; its length") fn vb_argp(i: u64) -> u64 {
    return argv(i, vb_path, 0, 4000);
}

fn b_num(i: u64, def: u64) -> u64 {
    if argc() <= i {
        return def;
    }
    let n = b_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 60 fuel 60 {
        let c = b_arg[j];
        if c >= '0' && c <= '9' && v < 100000000000000 {
            v = v * 10 + c - '0';
        }
        j = j + 1;
    }
    return v;
}

// ---- r3_bench's generators (store/drivers/r3_bench.tl b_mix, b_k32, b_v32) ----

@total fn b_mix(x: u64) -> u64 {
    let z = wadd(x, 11400714819323198485);
    z = (z ^ (z >> 30)) ^ rotl(z, 17);
    z = z ^ (z >> 27) ^ rotl(z, 41);
    z = z ^ (z >> 31) ^ rotl(z, 7);
    return z;
}

@span(p, 32) fn b_k32(p: u64, a: u64, b: u64) -> u64 {
    let x = b_mix(a ^ rotl(b, 21) ^ b_seed);
    let j = 0;
    while j < 4 fuel 4 {
        x = b_mix(x ^ j);
        pf_w64(p, 32, 8 * j, x);
        j = j + 1;
    }
    return 0;
}

@span(p, 32) fn b_v32(p: u64, x: u64) -> u64 {
    pf_zero(p, 32);
    pf_w64(p, 32, 24, bswap(b_mix(x) >> 8 | 1));
    return 0;
}

@span(return, 32) fn b_tk(t: u64) -> u64 {
    return mpt_sl(bufaddr(vb_tok), 128, 32 * (t % BT), 32);
}

@total fn b_now() -> u64 {
    syscall6(228, 1, bufaddr(vb_ts), 0, 0, 0, 0);
    return wadd(wmul(load64(bufaddr(vb_ts)), 1000000000), load64(bufaddr(vb_ts) + 8));
}

@total fn b_nap(ns: u64) -> u64 {
    if ns >= 1000000000 {
        return 0;
    }
    store64(bufaddr(vb_nts), 0);
    store64(bufaddr(vb_nts) + 8, ns);
    syscall6(35, bufaddr(vb_nts), 0, 0, 0, 0, 0);
    return 0;
}

@total fn b_put_ms(ns: u64) -> u64 {
    put_num(ns / 1000000);
    put('.');
    let f = (ns / 10000) % 100;
    if f < 10 {
        put('0');
    }
    put_num(f);
    return 0;
}

// " name=v": name is up to 8 ASCII bytes, the first in the low byte.
@total fn vb_kv(name: u64, v: u64) -> u64 {
    put(' ');
    let k = 0;
    while k < 8 fuel 8 {
        let c = (name >> (8 * k)) & 255;
        if c != 0 {
            put(c);
        }
        k = k + 1;
    }
    put('=');
    put_num(v);
    return 0;
}

@total fn vb_tag() -> u64 {
    put('r'); put('3'); put('_'); put('v'); put('3'); put('_'); put('b'); put('e'); put('n'); put('c'); put('h');
    return 0;
}

// ---- the build ----

// The streams: 0 the window's seen entries, 1 the ring, 2 + t token t's hot
// slots, 6 + t token t's bloat leaves, 10 the bloat accounts.
var vb_ring: u64;
var vb_window: u64;
var vb_holders: u64;
var vb_bloat: u64;
var vb_fill: u64;

@total fn vb_n(g: u64) -> u64 {
    if g == 0 {
        if vb_fill < vb_window {
            return vb_fill;
        }
        return vb_window;
    }
    if g == 1 {
        return vb_ring;
    }
    if g < 6 {
        return vb_holders;
    }
    if g < 10 {
        return vb_bloat;
    }
    return vb_bloat / 4;
}

// Entry j of stream g: its key into vb_key, its value into vb_val.
@total fn vb_gen(g: u64, j: u64) -> u64 {
    if g == 0 {
        let i = wadd(wsub(vb_fill, vb_n(0)), j);
        b_k32(bufaddr(vb_key), 1, i);
        b_v32(bufaddr(vb_val), i);
        return 0;
    }
    if g == 1 {
        // the fill's last i with i % ring == j
        let last = j;
        let rg = vb_ring;
        if rg > 0 && vb_fill > j {
            last = wadd(j, wmul(rg, wsub(wsub(vb_fill, 1), j) / rg));
        }
        b_k32(bufaddr(vb_key), 2, j);
        b_k32(bufaddr(vb_val), 3, last);
        return 0;
    }
    if g < 6 {
        b_k32(bufaddr(vb_key), wadd(8, g), j);
        b_v32(bufaddr(vb_val), wadd(j, 1));
        return 0;
    }
    if g < 10 {
        b_k32(bufaddr(vb_key), wadd(594, g), j);
        b_v32(bufaddr(vb_val), j ^ (wsub(g, 6) << 40));
        return 0;
    }
    b_k32(bufaddr(vb_key), 500, j);
    b_v32(bufaddr(vb_val), j);
    return 0;
}

// The owner of stream g's slots.
@span(return, 32) fn vb_owner(g: u64) -> u64 {
    if g < 2 {
        return bufaddr(vb_non);
    }
    if g < 6 {
        return b_tk(wsub(g, 2));
    }
    return b_tk(wsub(g, 6) % BT);
}

// x >> k (0 for k past 63)
@total fn vb_shr(x: u64, k: u64) -> u64 {
    if k > 63 {
        return 0;
    }
    return x >> k;
}

// 1 << k (k below 63)
@total fn vb_shl1(k: u64) -> u64 {
    if k > 62 {
        return 0;
    }
    return 1 << k;
}

@span(p, 32) fn vb_top(p: u64) -> u64 {
    return bswap(pf_r64(p, 32, 0));
}

// Entry j of stream g staged.
fn vb_stage1(g: u64, j: u64) -> u64 {
    vb_gen(g, j);
    if g == 10 {
        let rc = v2_put_account_h(bufaddr(vb_key), bufaddr(vb_key), 0, bufaddr(vb_val), bufaddr(v2_kempty), bufaddr(vb_zero));
        if rc != 0 {
            vb_fail = wadd(vb_fail, 1);
        }
        return rc;
    }
    let o = vb_owner(g);
    let rc2 = v2_put_slot_hh(o, o, bufaddr(vb_zero), bufaddr(vb_key), bufaddr(vb_val));
    if rc2 != 0 {
        vb_fail = wadd(vb_fail, 1);
    }
    return rc2;
}

var vb_tgen: u64;               // the build's ns outside the commits (generation, staging)
var vb_tcom: u64;               // and in them
var vb_tlast: u64;
var vb_verbose: u64;            // the build's VERBOSE (argument 9): a line per commit

fn vb_commit() -> u64 {
    vb_blk = wadd(vb_blk, 1);
    let t0 = b_now();
    vb_tgen = wadd(vb_tgen, wsub(t0, vb_tlast));
    let rc = v2_commit(vb_blk);
    vb_tlast = b_now();
    vb_tcom = wadd(vb_tcom, wsub(vb_tlast, t0));
    if vb_verbose == 1 {
        put('c'); put('o'); put('m'); put('m'); put('i'); put('t'); put(' ');
        put_num(vb_blk); put(' '); put_num(wsub(vb_tlast, t0) / 1000000); put(' '); put('m'); put('s'); put(10);
        flush();
    }
    if rc != 0 {
        put('c'); put('o'); put('m'); put('m'); put('i'); put('t'); put('='); put_num(rc); put(10);
        flush();
        vb_fail = wadd(vb_fail, 1);
    }
    return rc;
}

// Entry i of array a (0: vb_a, 1: vb_b); 0, a failure counted, when the
// arrays are not mapped or i is past VB_CAP.
fn vb_ar(a: u64, i: u64) -> u64 {
    if vb_a == 0 || vb_b == 0 || i >= VB_CAP {
        vb_fail = wadd(vb_fail, 1);
        return 0;
    }
    if a == 0 {
        return pf_r64(vb_a, VB_CAPB, i * 8);
    }
    return pf_r64(vb_b, VB_CAPB, i * 8);
}

fn vb_aw(a: u64, i: u64, v: u64) -> u64 {
    if vb_a == 0 || vb_b == 0 || i >= VB_CAP {
        vb_fail = wadd(vb_fail, 1);
        return 1;
    }
    if a == 0 {
        return pf_w64(vb_a, VB_CAPB, i * 8, v);
    }
    return pf_w64(vb_b, VB_CAPB, i * 8, v);
}

// Stream g staged and committed in batches of contiguous keys: 0, or 3 (a
// failure counted) when a range holds more than VB_CAP keys.
fn vb_stream(g: u64) -> u64 {
    let n = vb_n(g);
    let bmax = VB_BATCH;
    if g == 10 {
        bmax = VB_BATCHA;
    }
    // ranges by the keys' top sb bits, each at most ~3/4 of VB_CAP entries
    let sb = 0;
    while sb < 16 && (n >> sb) > (VB_CAP / 4) * 3 fuel 16 {
        sb = sb + 1;
    }
    let s = 0;
    while s < vb_shl1(sb) && s < 65536 fuel 65536 {
        let c = 0;
        while c < VB_SUB fuel 65536 {
            vb_cnt[c] = 0;
            c = c + 1;
        }
        let m = 0;
        let j = 0;
        while j < n && j < 1099511627776 fuel 1099511627776 {
            vb_gen(g, j);
            let top = vb_top(bufaddr(vb_key));
            let inr = 1;
            if sb > 0 && vb_shr(top, wsub(64, sb)) != s {
                inr = 0;
            }
            if inr == 1 {
                if m >= VB_CAP {
                    put('o'); put('v'); put('e'); put('r'); put(10);
                    flush();
                    vb_fail = wadd(vb_fail, 1);
                    return 3;
                }
                let sub = vb_shr(top, wsub(48, sb)) & 65535;
                vb_aw(0, m, (sub << 40) | j);
                vb_cnt[sub] = wadd(vb_cnt[sub], 1);
                m = m + 1;
            }
            j = j + 1;
        }
        // each bucket's start
        let acc = 0;
        c = 0;
        while c < VB_SUB fuel 65536 {
            let k = vb_cnt[c];
            vb_cnt[c] = acc;
            acc = wadd(acc, k);
            c = c + 1;
        }
        let q = 0;
        while q < m && q < VB_CAP fuel 134217728 {
            let e = vb_ar(0, q);
            let sub2 = (e >> 40) & 65535;
            vb_aw(1, vb_cnt[sub2], e);
            vb_cnt[sub2] = wadd(vb_cnt[sub2], 1);
            q = q + 1;
        }
        // out in key order (vb_cnt now holds each bucket's end), a commit
        // whenever the next bucket would pass bmax
        let inb = 0;
        let q0 = 0;
        c = 0;
        while c < VB_SUB fuel 65536 {
            let end = vb_cnt[c];
            if inb > 0 && wadd(inb, wsub(end, q0)) > bmax {
                vb_commit();
                inb = 0;
            }
            while q0 < end && q0 < VB_CAP fuel 134217728 {
                vb_stage1(g, vb_ar(1, q0) & 1099511627775);
                q0 = q0 + 1;
                inb = wadd(inb, 1);
            }
            c = c + 1;
        }
        if inb > 0 {
            vb_commit();
        }
        s = s + 1;
    }
    return 0;
}

fn vb_owners_init() -> u64 {
    let t = 0;
    while t < BT fuel 4 {
        b_k32(b_tk(t), 100, t);
        t = t + 1;
    }
    b_k32(bufaddr(vb_non), 200, 0);
    b_k32(bufaddr(vb_fee), 201, 0);
    b_k32(bufaddr(vb_code), 202, 0);
    return 0;
}

@span(o, 32) fn vb_put_owner(o: u64) -> u64 {
    if v2_put_account_h(o, o, 1, bufaddr(vb_zero), bufaddr(vb_code), bufaddr(vb_zero)) != 0 {
        vb_fail = wadd(vb_fail, 1);
    }
    return 0;
}

// The account trie at the bucket depth an import gives a trie of its size
// (store/v2.tl v2_depth_for, as store/v2_import.tl picks it), rather than
// the depth the commits' growth left (v2 deepens a trie only past 4 x
// v2_bk() leaves a bucket): 1 when it was rebuilt.
fn vb_fix_acct() -> u64 {
    let d0 = v2_tr_d(v2_trp(0));
    if d0 == 0 {
        return 0;
    }
    let want0 = v2_depth_for(v2_s_cnt(v2_sp(0, 0, 0)));
    if want0 == d0 {
        return 0;
    }
    v2_acct_trie_rebuild(want0);
    return 1;
}

// Owner o's storage trie the same way.
@span(o, 32) fn vb_fix_owner(o: u64) -> u64 {
    let t = v2_trie_find(o);
    if t == V2_NONE {
        return 0;
    }
    let d = v2_tr_d(v2_trp(t));
    let want = v2_depth_for(v2_s_cnt(v2_sp(t, 0, 0)));
    if want == d {
        return 0;
    }
    v2_trie_drop(t);
    let t2 = v2_trie_new(o, 0, want);
    v2_trie_fill(t2);
    return 1;
}

// Owner o's bucket depth, 0 without buckets.
@span(o, 32) fn vb_depth(o: u64) -> u64 {
    let t = v2_trie_find(o);
    if t == V2_NONE {
        return 0;
    }
    return v2_tr_d(v2_trp(t));
}

fn vb_build() -> u64 {
    let pn = vb_argp(2);
    if pn >= 4000 {
        return 2;
    }
    vb_path[pn] = 0;
    vb_bloat = b_num(3, 0);
    vb_ring = b_num(4, 3000000);
    vb_window = b_num(5, 1000000);
    vb_holders = b_num(6, 2000);
    b_seed = b_num(7, 1);
    let bucket = b_num(8, 0);
    vb_verbose = b_num(9, 0) & 1;
    if vb_ring == 0 || vb_holders == 0 || vb_bloat > 4294967296 {
        return 2;
    }
    vb_fill = vb_ring;
    if vb_window > vb_fill {
        vb_fill = vb_window;
    }
    keccak_use_jit();
    if bucket != 0 {
        v2_config(bucket);
    }
    let t0 = b_now();
    vb_tlast = t0;
    if v2_create(bufaddr(vb_path), 0) != 0 {
        put_num(4); put(10); flush();
        return 4;
    }
    vb_a = mpt_block(VB_CAPB, 1);
    vb_b = mpt_block(VB_CAPB, 1);
    if vb_a == 0 || vb_b == 0 {
        return 3;
    }
    vb_owners_init();
    // the six owners first (every later slot batch names an existing one)
    let t = 0;
    while t < BT fuel 4 {
        vb_put_owner(b_tk(t));
        t = t + 1;
    }
    vb_put_owner(bufaddr(vb_non));
    vb_put_owner(bufaddr(vb_fee));
    vb_commit();
    // the bloat accounts, the bloat leaves, then the nonce trie and the hot
    // slots (a hot slot wins over a colliding bloat leaf, as in sr-h2h)
    let rs = 0;
    if vb_bloat >= 4 {
        rs = vb_stream(10);
    }
    let g = 6;
    while g < 10 && vb_bloat > 0 && rs == 0 fuel 4 {
        rs = vb_stream(g);
        g = g + 1;
    }
    if rs == 0 {
        rs = vb_stream(0);
    }
    if rs == 0 {
        rs = vb_stream(1);
    }
    g = 2;
    while g < 6 && rs == 0 fuel 4 {
        rs = vb_stream(g);
        g = g + 1;
    }
    if rs != 0 {
        return rs;
    }
    // every big trie at an import's bucket depth, then committed
    let fx = vb_fix_acct();
    t = 0;
    while t < BT fuel 4 {
        fx = wadd(fx, vb_fix_owner(b_tk(t)));
        t = t + 1;
    }
    fx = wadd(fx, vb_fix_owner(bufaddr(vb_non)));
    if fx > 0 {
        vb_commit();
    }
    let rc = v2_root(bufaddr(vb_root));
    let el = wsub(b_now(), t0);
    vb_tag();
    put(' '); put('g'); put('e'); put('n');
    vb_kv(0x74616f6c62, vb_bloat);
    vb_kv(0x676e6972, vb_ring);
    vb_kv(0x776f646e6977, vb_window);
    vb_kv(0x737265646c6f68, vb_holders);
    vb_kv(0x7374696d6d6f63, vb_blk);
    vb_kv(0x74656b637562, v2_bk());
    vb_kv(0x73, el / 1000000000);
    vb_kv(0x735f6e6567, vb_tgen / 1000000000);
    vb_kv(0x735f74696d6d6f63, vb_tcom / 1000000000);
    vb_kv(0x6c696166, wadd(vb_fail, rc));
    vb_kv(0x64656c6c69666572, fx);
    vb_kv(0x746363615f64, v2_tr_d(v2_trp(0)));
    vb_kv(0x6b6f745f64, vb_depth(b_tk(0)));
    vb_kv(0x6e6f6e5f64, vb_depth(bufaddr(vb_non)));
    vb_kv(0x38746f6f72, pf_r64(bufaddr(vb_root), 32, 0));
    put(10);
    flush();
    v2_close();
    if vb_fail != 0 || rc != 0 {
        return 1;
    }
    return 0;
}

// ---- the run ----

// One slot write: to r3 and, with CHECK, staged into v2.
@span(o, 32, k, 32, v, 32) fn vb_w(o: u64, k: u64, v: u64) -> u64 {
    r3_slot_sp(r3_prod(0), o, k, v);
    if vb_check == 1 {
        if v2_put_slot_hh(o, o, bufaddr(vb_zero), k, v) != 0 {
            vb_fail = wadd(vb_fail, 1);
        }
        vb_staged = wadd(vb_staged, 1);
    }
    return 0;
}

fn vb_nonce_tx(i: u64) -> u64 {
    let rg = vb_ring;
    if rg == 0 {
        return 0;
    }
    b_k32(bufaddr(vb_key), 1, i);
    b_v32(bufaddr(vb_val), i);
    vb_w(bufaddr(vb_non), bufaddr(vb_key), bufaddr(vb_val));
    b_k32(bufaddr(vb_key), 2, i % rg);
    b_k32(bufaddr(vb_val), 3, i);
    vb_w(bufaddr(vb_non), bufaddr(vb_key), bufaddr(vb_val));
    if i >= vb_window {
        b_k32(bufaddr(vb_key), 1, wsub(i, vb_window));
        vb_w(bufaddr(vb_non), bufaddr(vb_key), bufaddr(vb_zero));
    }
    return 0;
}

fn vb_balance(t: u64, h: u64, x: u64) -> u64 {
    b_k32(bufaddr(vb_key), wadd(10, t), h);
    b_v32(bufaddr(vb_val), x);
    vb_w(b_tk(t), bufaddr(vb_key), bufaddr(vb_val));
    return 0;
}

@total fn vb_ws(r: u64, k: u64) -> u64 {
    let s = 0;
    let w = 0;
    while w < r && w < 16 fuel 16 {
        s = wadd(s, r3_wstat(w, k));
        w = w + 1;
    }
    return s;
}

// Stat k summed over the workers since the first measured block.
@total fn vb_wd(r: u64, k: u64) -> u64 {
    let s = 0;
    let w = 0;
    while w < r && w < 16 fuel 16 {
        s = wadd(s, wsub(r3_wstat(w, k), vb_svw[((w & 15) << 5) | (k & 31)]));
        w = w + 1;
    }
    return s;
}

// x * 1000 / n (n below 2^40)
@total fn b_milli(x: u64, n: u64) -> u64 {
    if n == 0 || n >= 1099511627776 {
        return 0;
    }
    let q = x / n;
    let rem = x % n;
    if q >= 1125899906842624 {
        return q;
    }
    return q * 1000 + rem * 1000 / n;
}

@total fn b_sort_lat(n: u64) -> u64 {
    let i = 1;
    while i < n && i < 4096 fuel 4096 {
        let x = vb_lat[i];
        let j = i;
        while j > 0 && j < 4096 && vb_lat[j - 1] > x fuel 4096 {
            vb_lat[j] = vb_lat[j - 1];
            j = j - 1;
        }
        if j < 4096 {
            vb_lat[j] = x;
        }
        i = i + 1;
    }
    return 0;
}

fn vb_snap(r: u64) -> u64 {
    let w = 0;
    while w < r && w < 16 fuel 16 {
        let k = 0;
        while k < 32 fuel 32 {
            vb_svw[(w << 5) | k] = r3_wstat(w, k);
            k = k + 1;
        }
        w = w + 1;
    }
    return 0;
}

fn vb_run() -> u64 {
    let pn = vb_argp(2);
    if pn >= 4000 {
        return 2;
    }
    vb_path[pn] = 0;
    let r = b_num(3, 8);
    let txs = b_num(4, 40000);
    let blocks = b_num(5, 10);
    let warm = b_num(6, 0);
    vb_ring = b_num(7, 3000000);
    vb_window = b_num(8, 1000000);
    let holders = b_num(9, 2000);
    let flush = b_num(10, 16384);
    b_seed = b_num(11, 1);
    let pace = b_num(12, 400) % 100000;
    r3_config_ahead(b_num(13, 4));
    v3p_pmode = b_num(14, 3);
    vb_check = b_num(15, 0) & 1;
    r3_config_tail(b_num(16, 0), b_num(17, 0));
    let wup = b_num(18, 0);
    if r == 0 || r > 16 || vb_ring == 0 || holders == 0 || blocks > 4000 || warm > 4000 {
        return 2;
    }
    vb_fill = vb_ring;
    if vb_window > vb_fill {
        vb_fill = vb_window;
    }
    keccak_use_jit();
    if v2_open(bufaddr(vb_path)) != 0 {
        put_num(3); put(10); flush();
        return 3;
    }
    vb_owners_init();
    let w = 0;
    while w < 16 fuel 16 {
        v3p_slot[w] = 0;
        w = w + 1;
    }
    let ts = b_now();
    if r3_start(r, 0, flush) != 0 {
        return 4;
    }
    if wup > 0 {
        // disk3's warm-up of the nonce trie after an r3 start (node/
        // state_disk3_r3.tl d3s_warm), waited for at most WARMUP ms
        r3_warm(r3_prod(0), bufaddr(vb_non));
        r3_warm_wait(wup);
    }
    let start_ns = wsub(b_now(), ts);
    let i = vb_fill;
    let x = b_seed;
    let bn = 1;
    let n = 0;
    let exec = 0;
    let writes = 0;
    let warm_ns = 0;
    let tw = b_now();
    vb_snap(r);
    while n < wadd(warm, blocks) && n < 8192 fuel 8192 {
        if n == warm && warm > 0 {
            warm_ns = wsub(b_now(), tw);
            vb_snap(r);
            exec = 0;
            writes = 0;
        }
        let cpl = vb_ws(r, 10);
        let te = b_now();
        let k = 0;
        let wb = 0;
        while k < txs && k < 10000000 fuel 10000000 {
            vb_nonce_tx(i);
            i = wadd(i, 1);
            wb = wadd(wb, 3);
            x = b_mix(x);
            let tok = x % BT;
            vb_balance(tok, (x >> 8) % holders, x >> 3);
            vb_balance(tok, (x >> 24) % holders, x >> 5);
            wb = wadd(wb, 2);
            if (x >> 40) % 4 != 0 {
                vb_balance(0, (x >> 44) % holders, x >> 7);
                wb = wadd(wb, 1);
            }
            k = k + 1;
            if pace != 0 && k % 256 == 0 && txs > 0 {
                let due = (pace * 1000000 / txs) * k;
                let el = wsub(b_now(), te);
                if el < due {
                    b_nap(wsub(due, el));
                }
            }
        }
        // the fee writes, numbered by measured block as r3_bench's (and
        // sr-h2h's: a warm block's number wraps below 0)
        let f = 0;
        while f < 3 fuel 3 {
            b_k32(bufaddr(vb_key), 300, f);
            b_v32(bufaddr(vb_val), wadd(wsub(n, warm), f));
            vb_w(bufaddr(vb_fee), bufaddr(vb_key), bufaddr(vb_val));
            f = f + 1;
        }
        wb = wadd(wb, 3);
        let tc = b_now();
        exec = wadd(exec, wsub(tc, te));
        writes = wadd(writes, wb);
        r3_close(r3_prod(0), bn);
        let e = r3_root(bn, bufaddr(vb_root));
        let lat = wsub(b_now(), tc);
        if e != 0 {
            put('r'); put('3'); put(' '); put('e'); put('r'); put('r'); put('='); put_num(e); put(10);
            flush();
            return 3;
        }
        let ok = 1;
        if vb_check == 1 {
            if v2_root_pending(bufaddr(vb_root2)) != 0 || v2_eq32(bufaddr(vb_root), bufaddr(vb_root2)) == 0 {
                vb_fail = wadd(vb_fail, 1);
                ok = 0;
            }
        }
        if n >= warm && n - warm < 4096 {
            vb_lat[wsub(n, warm) % 4096] = lat;
        }
        vb_tag();
        vb_kv(0x6b636f6c62, bn);
        let iw = 0;
        if n < warm {
            iw = 1;
        }
        vb_kv(0x6d726177, iw);
        vb_kv(0x736574697277, wb);
        put(' '); put('r'); put('o'); put('o'); put('t'); put('_'); put('m'); put('s'); put('=');
        b_put_ms(lat);
        vb_kv(0x73755f757063, wsub(vb_ws(r, 10), cpl) / 1000);
        vb_kv(0x736c6165766572, vb_ws(r, 6));
        if vb_check == 1 {
            vb_kv(0x6b6f5f3276, ok);
        }
        vb_kv(0x38746f6f72, pf_r64(bufaddr(vb_root), 32, 0));
        put(10);
        flush();
        bn = wadd(bn, 1);
        n = n + 1;
    }
    let ntx = wmul(txs, blocks);
    if ntx == 0 {
        ntx = 1;
    }
    r3_stop(r3_prod(0));
    b_sort_lat(blocks);
    let cpu = vb_wd(r, 10);
    vb_tag();
    vb_kv(0x52, r);
    vb_kv(0x737874, txs);
    vb_kv(0x736b636f6c62, blocks);
    vb_kv(0x6d726177, warm);
    vb_kv(0x6873756c66, flush);
    vb_kv(0x65646f6d70, v3p_pmode);
    vb_kv(0x6c696174, r3_tailw);
    if blocks > 0 {
        put(' '); put('r'); put('o'); put('o'); put('t'); put('_'); put('m'); put('s'); put('_'); put('m'); put('e'); put('d'); put('=');
        b_put_ms(vb_lat[(blocks / 2) % 4096]);
        put(' '); put('p'); put('9'); put('0'); put('=');
        b_put_ms(vb_lat[((blocks / 10) * 9 + (blocks % 10) * 9 / 10) % 4096]);
        put(' '); put('m'); put('a'); put('x'); put('=');
        b_put_ms(vb_lat[wsub(blocks, 1) % 4096]);
    }
    put(' '); put('c'); put('p'); put('u'); put('_'); put('u'); put('s'); put('_'); put('t'); put('x'); put('=');
    b_put_ms(b_milli(cpu, ntx));
    put(' '); put('e'); put('x'); put('e'); put('c'); put('_'); put('n'); put('s'); put('_'); put('t'); put('x'); put('=');
    put_num(exec / ntx);
    put(' '); put('h'); put('a'); put('s'); put('h'); put('e'); put('s'); put('_'); put('t'); put('x'); put('=');
    put_num(vb_wd(r, 5) / ntx);
    put(' '); put('r'); put('e'); put('v'); put('e'); put('a'); put('l'); put('s'); put('_'); put('k'); put('t'); put('x'); put('=');
    put_num(b_milli(vb_wd(r, 6), ntx));
    put(' '); put('l'); put('i'); put('v'); put('e'); put('_'); put('m'); put('i'); put('b'); put('=');
    put_num(vb_ws(r, 7) / 8192);
    put(' '); put('s'); put('t'); put('a'); put('r'); put('t'); put('_'); put('m'); put('s'); put('=');
    put_num(start_ns / 1000000);
    put(' '); put('w'); put('a'); put('r'); put('m'); put('_'); put('m'); put('s'); put('=');
    put_num(warm_ns / 1000000);
    // the provider over the measured blocks (r3_wstat 28..31)
    put(' '); put('r'); put('e'); put('v'); put('_'); put('m'); put('s'); put('=');
    put_num(vb_wd(r, 28) / 1000000);
    put(' '); put('p'); put('r'); put('o'); put('v'); put('_'); put('m'); put('s'); put('=');
    put_num(vb_wd(r, 29) / 1000000);
    put(' '); put('p'); put('a'); put('g'); put('e'); put('s'); put('=');
    put_num(vb_wd(r, 30));
    put(' '); put('a'); put('n'); put('s'); put('w'); put('e'); put('r'); put('s'); put('=');
    put_num(vb_wd(r, 31));
    if vb_check == 1 {
        vb_kv(0x646567617473, vb_staged);
    }
    vb_kv(0x6c696166, vb_fail);
    vb_kv(0x38746f6f72, pf_r64(bufaddr(vb_root), 32, 0));
    put(10);
    flush();
    v2_close();
    if vb_fail != 0 {
        return 1;
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        return 2;
    }
    let ml = b_argv(1);
    if ml >= 1 && b_arg[0] == 'b' {
        return vb_build();
    }
    if ml >= 1 && b_arg[0] == 'r' {
        return vb_run();
    }
    return 2;
}

unitless b_put_ms "prints nanoseconds as milliseconds and returns 0, not a time";
