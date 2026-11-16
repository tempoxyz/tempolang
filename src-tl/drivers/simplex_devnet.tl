// Replay gate over a live Tempo devnet (consensus/devnet_fixtures.tl): the
// finalization certificates of 4 live validators (of 5; tempo v1.18.3, T13,
// epoch 0), as consensus_getFinalization served them, through a passive
// voter (consensus/simplex.tl, n = 5, observer index 5, elector V1 as T12+
// uses) with BLS verification (consensus/verify.tl) against the network
// identity from genesis. Lines (captured over RPC):
//   I <identity>                      group key (G2), from genesis extraData
//   A <index> <fee recipient>         validator index (sorted keys) -> address
//   K <height> <view> <hash> <miner> <certificate hex>
//   T <height> <hash>                 eth_getBlockByNumber('finalized') then
// Checks, per K: the certificate decodes as an epoch-0 finalization of that
// view whose payload is the block hash; it BLS-verifies (argv[1] "all": every
// certificate; default "quick": the last three, the eth-finalized block among
// them, plus a copy with one flipped signature byte that must fail); the
// voter reports exactly that (view, digest) finalized, with the certificate
// bytes; and when the next K is the next view, the leader the voter elects
// for it from this certificate's seed (commonware elector::Random V1) is the
// validator whose fee recipient mined that block. At the end the T block
// must be the last K, finalized by the voter. Prints counts and "ok"; exits
// 1 on any mismatch.
// Build: rt.tl crypto/sha256.tl, the crypto/bls12381_*.tl files of
// consensus/verify.tl, consensus/simplex.tl consensus/codec.tl
// consensus/verify.tl consensus/devnet_fixtures.tl drivers/simplex_devnet.tl

var dv_pos: u64;
var dv_buf: u64;
var dv_line: u64;
var dv_fail: u64;
var dv_tmp: u64;
var dv_hash: u64;
var dv_miner: u64;
var dv_ident: u64;
var dv_gen: u64;
var dv_addr: u64;
var dv_nval: u64;
var dv_all: u64;
var dv_nk: u64;
var dv_k: u64;
var dv_ver: u64;
var dv_fin: u64;
var dv_fin_view: u64;
var dv_fin_cert: u64;
var dv_fin_dig: u64;
var dv_matched: u64;
var dv_lead_ok: u64;
var dv_prev_view: u64;
var dv_last_h: u64;
var dv_last_ok: u64;
var dv_last_hash: u64;
var dv_tamper: u64;
var dv_tip_ok: u64;
var dv_arg: [u8; 8];

fn dv_bad(code: u64) -> u64 {
    dv_fail = dv_fail + 1;
    put('f'); put('a'); put('i'); put('l'); put(' ');
    put_num(dv_line); put(' '); put_num(code); put(10);
    return 0;
}

fn dv_sp() -> u64 {
    while dv_pos < dvf_len && load8(dv_buf + dv_pos) == ' ' fuel 64 {
        dv_pos = dv_pos + 1;
    }
    return 0;
}

fn dv_num() -> u64 {
    dv_sp();
    let v = 0;
    while dv_pos < dvf_len fuel 24 {
        let c = load8(dv_buf + dv_pos);
        if c < '0' || c > '9' {
            return v;
        }
        v = wadd(wmul(v, 10), c - '0');
        dv_pos = dv_pos + 1;
    }
    return v;
}

fn dv_nib(c: u64) -> u64 {
    if c >= 'a' {
        return c - 'a' + 10;
    }
    return c - '0';
}

fn dv_hex(dst: u64) -> u64 {
    dv_sp();
    let n = 0;
    while dv_pos + 1 < dvf_len fuel 4096 {
        let c = load8(dv_buf + dv_pos);
        if c == ' ' || c == 10 {
            return n;
        }
        store8(dst + n, dv_nib(c) * 16 + dv_nib(load8(dv_buf + dv_pos + 1)));
        n = n + 1;
        dv_pos = dv_pos + 2;
    }
    return n;
}

fn dv_eol() -> u64 {
    while dv_pos < dvf_len && load8(dv_buf + dv_pos) != 10 fuel 8192 {
        dv_pos = dv_pos + 1;
    }
    dv_pos = dv_pos + 1;
    return 0;
}

// --- hooks (passive observer) --------------------------------------------------

fn node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 {
    return 0;
}

fn node_verify(parent: u64, digest: u64) -> u64 {
    return 1;
}

fn node_certify(digest: u64) -> u64 {
    return 1;
}

fn node_block(digest: u64, bytes: u64, len: u64) -> u64 {
    return 0;
}

fn node_finalized(digest: u64, epoch: u64, view: u64, cert: u64, certlen: u64) -> u64 {
    dv_fin = dv_fin + 1;
    dv_fin_view = view;
    dv_fin_cert = certlen;
    sx_copy(dv_fin_dig, digest, 32);
    return 0;
}

fn journal_persist(addr: u64, len: u64) -> u64 {
    return 0;
}

// --- checks --------------------------------------------------------------------

// Index of the validator whose fee recipient is the 20 bytes at a, or 99.
fn dv_index_of(a: u64) -> u64 {
    let i = 0;
    while i < dv_nval fuel 16 {
        if sx_eq(dv_addr + 20 * i, a, 20) == 1 {
            return i;
        }
        i = i + 1;
    }
    return 99;
}

fn dv_count_k() -> u64 {
    let p = 0;
    let n = 0;
    let bol = 1;
    while p < dvf_len fuel 1048576 {
        let c = load8(dv_buf + p);
        if bol == 1 && c == 'K' {
            n = n + 1;
        }
        bol = 0;
        if c == 10 {
            bol = 1;
        }
        p = p + 1;
    }
    return n;
}

fn dv_line_k() -> u64 {
    let h = dv_num();
    let v = dv_num();
    dv_hex(dv_hash);
    dv_hex(dv_miner);
    let n = dv_hex(dv_tmp);
    dv_k = dv_k + 1;
    // The previous certificate's seed elected this view's leader.
    if dv_prev_view != 0 && v == dv_prev_view + 1 {
        sx_select(0);
        let l = sx_leader(v);
        if l == SX_NOLEADER || l != dv_index_of(dv_miner) {
            return dv_bad(1);
        }
        dv_lead_ok = dv_lead_ok + 1;
    }
    if cw_decode_cert(dv_tmp, n) != 1 || cw_kind != VoteKind.Finalize || cw_epoch != 0 || cw_view != v || sx_eq(cw_payload, dv_hash, 32) != 1 {
        return dv_bad(2);
    }
    if dv_all == 1 || dv_k + 3 > dv_nk {
        if cwv_cert(dv_ident) != 1 {
            return dv_bad(3);
        }
        dv_ver = dv_ver + 1;
        if dv_k == dv_nk {
            // One flipped seed-signature byte must fail.
            let a = dv_tmp + n - 10;
            store8(a, load8(a) ^ 1);
            if cw_decode_cert(dv_tmp, n) == 1 && cwv_cert(dv_ident) == 1 {
                return dv_bad(4);
            }
            store8(a, load8(a) ^ 1);
            dv_tamper = dv_tamper + 1;
            cw_decode_cert(dv_tmp, n);
        }
    }
    let f0 = dv_fin;
    sx_select(0);
    sx_on_cert(dv_k, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, dv_tmp, n);
    if dv_fin != f0 + 1 || dv_fin_view != v || dv_fin_cert != n || sx_eq(dv_fin_dig, dv_hash, 32) != 1 {
        return dv_bad(5);
    }
    dv_matched = dv_matched + 1;
    dv_prev_view = v;
    dv_last_h = h;
    dv_last_ok = 1;
    sx_copy(dv_last_hash, dv_hash, 32);
    return 0;
}

fn dv_line_t() -> u64 {
    let h = dv_num();
    dv_hex(dv_hash);
    if dv_last_ok != 1 || h != dv_last_h || sx_eq(dv_hash, dv_last_hash, 32) != 1 {
        return dv_bad(6);
    }
    dv_tip_ok = 1;
    return 0;
}

fn dv_kv(a: u64, b: u64, v: u64) -> u64 {
    put(' '); put(a); put(b); put('='); put_num(v);
    return 0;
}

var dv_tempo: [u8; 5] = "TEMPO";

fn main() -> u64 {
    dv_tmp = arena_alloc(8192);
    dv_hash = arena_alloc(64);
    dv_miner = arena_alloc(64);
    dv_ident = arena_alloc(128);
    dv_gen = arena_alloc(32);
    dv_addr = arena_alloc(20 * 16);
    dv_fin_dig = arena_alloc(32);
    dv_last_hash = arena_alloc(32);
    dv_buf = arena_alloc(1048576);
    dvf_load(dv_buf, 1048576);
    let i = 0;
    if argc() > 1 {
        argv(1, dv_arg, 0, 8);
        if dv_arg[0] == 'a' {
            dv_all = 1;
        }
    }
    let ns = arena_alloc(8);
    i = 0;
    while i < 5 fuel 5 {
        store8(ns + i, dv_tempo[i]);
        i = i + 1;
    }
    cw_init();
    cwv_init(ns, 5);
    sxv_init(0, 5, 5, 1, 0, 0, 1000000, dv_gen);
    sx_elector(0, SX_EL_V1);
    dv_nk = dv_count_k();
    while dv_pos < dvf_len fuel 1048576 {
        dv_line = dv_line + 1;
        let op = load8(dv_buf + dv_pos);
        dv_pos = dv_pos + 1;
        if op == 'I' {
            dv_hex(dv_ident);
        } else if op == 'A' {
            let k = dv_num();
            if k < 16 {
                dv_hex(dv_addr + 20 * k);
                if k + 1 > dv_nval {
                    dv_nval = k + 1;
                }
            }
        } else if op == 'K' {
            dv_line_k();
        } else if op == 'T' {
            dv_line_t();
        }
        dv_eol();
    }
    put('d'); put('e'); put('v'); put('n'); put('e'); put('t');
    dv_kv('k', 's', dv_k);
    dv_kv('f', 'n', dv_matched);
    dv_kv('v', 'f', dv_ver);
    dv_kv('t', 'p', dv_tamper);
    dv_kv('l', 'd', dv_lead_ok);
    dv_kv('t', 'i', dv_tip_ok);
    if dv_fail == 0 {
        put(' '); put('o'); put('k');
    }
    put(10);
    flush();
    if dv_fail != 0 || dv_matched != dv_nk || dv_tip_ok != 1 || dv_tamper != 1 || dv_lead_ok == 0 {
        return 1;
    }
    return 0;
}

@legacy;
