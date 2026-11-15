// Sender cache microbench (not a test): for each "R <raw block hex>" line,
// times over the block's txs (one core): mp_tx_hash (encode + keccak, what
// vt_mempool_hints and, before mh_*, node_finalized's mp_seen each paid per
// tx), sc_put, sc_hint, and recover_sender one at a time; then for an
// "S <blocks> <txs> <depth> <rounds>" line simulates the cache's hit rate
// for a stream of <blocks> blocks of <txs> random hashes, each admitted
// (sc_put) <depth> blocks before its block's hints are made, the block then
// finalized (sc_del), against the old direct-mapped table (131,072 entries,
// no eviction), <rounds> extra puts per tx standing in for the other
// sources' re-puts (pr_classify, recovery workers). Prints RESULT lines.

const SW_TXS = 1;
const B_TXS = 1;
const OLD_N = 131072;
var hints: u64;
var w_eof: u64;
var ts: u64;
var bs: u64;
var old_tab: u64;
var m_a: [u8; 32] = "RESULT scbench txs=";
var m_b: [u8; 16] = " hash_ns=";
var m_c: [u8; 16] = " put_ns=";
var m_d: [u8; 16] = " hint_ns=";
var m_e: [u8; 16] = " recover_ns=";
var m_f: [u8; 16] = " hit=";
var m_g: [u8; 32] = "RESULT scsim blocks=";
var m_h: [u8; 16] = " txs=";
var m_i: [u8; 16] = " depth=";
var m_j: [u8; 24] = " new_hit_pct_x10=";
var m_k: [u8; 24] = " old_hit_pct_x10=";
var m_l: [u8; 16] = " block_ms=";
var m_m: [u8; 16] = " repl=";
var m_n: [u8; 16] = " rounds=";
var m_o: [u8; 16] = " decode_us=";

fn now_ns() -> u64 {
    syscall6(228, 1, ts, 0, 0, 0, 0);
    return load64(ts) * 1000000000 + load64(ts + 8);
}

fn put_str(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn w_line() -> u64 {
    let e = ip;
    while 1 fuel 1000000000 {
        while e < in_len fuel IN_CAP {
            if inb[e] == '\n' {
                return e;
            }
            e = e + 1;
        }
        if w_eof == 1 {
            if ip < in_len {
                return in_len;
            }
            return in_len + 1;
        }
        if ip > 0 {
            let n = in_len - ip;
            let i = 0;
            while i < n fuel IN_CAP {
                inb[i] = inb[ip + i];
                i = i + 1;
            }
            e = e - ip;
            in_len = n;
            ip = 0;
        }
        if in_len == IN_CAP {
            exit(3);
        }
        let r = read(0, inb, in_len, IN_CAP - in_len);
        if r == 0 || r > IN_CAP {
            w_eof = 1;
        } else {
            in_len = in_len + r;
        }
    }
    return in_len + 1;
}

fn do_r(n: u64) -> u64 {
    let td = now_ns();
    pn = 1;
    codec_err = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, raw, raw + n);
    if e != 0 || rd_end != raw + n {
        return 0;
    }
    td = now_ns() - td;
    let txs = fld(0, SW_TXS);
    let nt = pl[txs];
    if nt == 0 || nt > MAX_TX {
        return 0;
    }
    let t0 = now_ns();
    let k = 0;
    while k < nt fuel MAX_TX {
        mp_tx_hash(pv[txs] + k);
        mem_copy(bs + k * 32, mp_hh, 32);
        k = k + 1;
    }
    let t1 = now_ns();
    k = 0;
    while k < nt fuel MAX_TX {
        sc_put(bs + k * 32, bs + k * 32, 0, 0, bs);
        k = k + 1;
    }
    let t2 = now_ns();
    let hit = 0;
    k = 0;
    while k < nt fuel MAX_TX {
        hit = hit + sc_hint(bs + k * 32, hints + k * 21);
        k = k + 1;
    }
    let t3 = now_ns();
    k = 0;
    while k < nt fuel MAX_TX {
        recover_sender(pv[txs] + k, hints + k * 21 + 1);
        k = k + 1;
    }
    let t4 = now_ns();
    put_str(bufaddr(m_a));
    put_num(nt);
    put_str(bufaddr(m_b));
    put_num((t1 - t0) / nt);
    put_str(bufaddr(m_c));
    put_num((t2 - t1) / nt);
    put_str(bufaddr(m_d));
    put_num((t3 - t2) / nt);
    put_str(bufaddr(m_e));
    put_num((t4 - t3) / nt);
    put_str(bufaddr(m_f));
    put_num(hit);
    put_str(bufaddr(m_o));
    put_num(td / 1000);
    put('\n');
    return 0;
}

// Random hash j of block b into dst (first word nonzero).
fn sim_h(b: u64, j: u64, dst: u64) -> u64 {
    let x = wmul(b * 1000003 + j + 1, 11400714819323198485);
    x = wmul(x ^ (x >> 30), 13787848793156543929);
    x = wmul(x ^ (x >> 27), 10723151780598845931);
    x = x ^ (x >> 31);
    store64(dst, x | 1);
    store64(dst + 8, wadd(wmul(x, 6364136223846793005), 1442695040888963407));
    store64(dst + 16, b);
    store64(dst + 24, j);
    return 0;
}

fn old_put(h: u64) -> u64 {
    let e = old_tab + (load64(h) & (OLD_N - 1)) * 32;
    mem_copy(e, h, 32);
    return 0;
}

fn old_get(h: u64) -> u64 {
    let e = old_tab + (load64(h) & (OLD_N - 1)) * 32;
    return mem_eq(e, h, 32);
}

fn do_s(nb: u64, nt: u64, depth: u64, rounds: u64) -> u64 {
    let hit = 0;
    let ohit = 0;
    let tot = 0;
    let r0 = vt_n_sc_repl;
    let tm = 0;
    let b = 0;
    while b < nb + depth fuel 1000000 {
        // admission of block b's txs (and the re-puts of earlier ones)
        if b < nb {
            let j = 0;
            while j < nt fuel MAX_TX {
                sim_h(b, j, bs);
                sc_put(bs, bs, 0, 0, bs);
                old_put(bs);
                let q = 0;
                while q < rounds fuel 16 {
                    // a re-put of a tx admitted q + 1 blocks ago
                    if b > q {
                        sim_h(b - q - 1, j, bs);
                        sc_put(bs, bs, 0, 0, bs);
                        old_put(bs);
                    }
                    q = q + 1;
                }
                j = j + 1;
            }
        }
        // block b - depth: its hints, then finalized
        if b >= depth {
            let c = b - depth;
            let t0 = now_ns();
            let j = 0;
            while j < nt fuel MAX_TX {
                sim_h(c, j, bs);
                hit = hit + sc_hint(bs, hints);
                ohit = ohit + old_get(bs);
                j = j + 1;
            }
            j = 0;
            while j < nt fuel MAX_TX {
                sim_h(c, j, bs);
                sc_del(bs);
                j = j + 1;
            }
            tm = tm + now_ns() - t0;
            tot = tot + nt;
        }
        b = b + 1;
    }
    put_str(bufaddr(m_g));
    put_num(nb);
    put_str(bufaddr(m_h));
    put_num(nt);
    put_str(bufaddr(m_i));
    put_num(depth);
    put_str(bufaddr(m_n));
    put_num(rounds);
    put_str(bufaddr(m_j));
    put_num(hit * 1000 / tot);
    put_str(bufaddr(m_k));
    put_num(ohit * 1000 / tot);
    put_str(bufaddr(m_m));
    put_num(vt_n_sc_repl - r0);
    put_str(bufaddr(m_l));
    put_num(tm / nb / 1000000);
    put('\n');
    return 0;
}

fn main() -> u64 {
    hash_use_jit();
    secp256k1_use_jit();
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    tmp = arena_alloc(64);
    hints = arena_alloc(MAX_TX * 21 + 64);
    ts = arena_alloc(16);
    bs = arena_alloc(MAX_TX * 32);
    old_tab = arena_alloc(OLD_N * 32);
    mp_enable();
    while 1 fuel 1000000000 {
        skip_sp();
        let e = w_line();
        if e > in_len {
            break;
        }
        let c = inb[ip];
        if c == 'R' {
            ip = ip + 1;
            let n = get_hex(raw);
            ip = e;
            do_r(n);
        } else if c == 'S' {
            ip = ip + 1;
            skip_sp();
            let nb = get_dec();
            skip_sp();
            let nt = get_dec();
            skip_sp();
            let d = get_dec();
            skip_sp();
            let rr = get_dec();
            ip = e;
            do_s(nb, nt, d, rr);
        } else {
            ip = e;
        }
        flush();
    }
    flush();
    return 0;
}
@legacy;
