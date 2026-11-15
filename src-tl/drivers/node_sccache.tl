// Sender cache checks (tests/node/sccache/run.sh): node/mempool.tl's sc_*
// (the validator's tx hash -> sender cache), sc_hint (a block's sender
// hints from it, as voter.tl vt_mempool_hints makes them), mp_seen's and
// mp_seen_hashes' eviction of a finalized block's transactions and the
// kept block hashes (mh_*). Lines on stdin:
//
//   U                  unit checks: hit, miss, a one-byte different hash
//                      missing, sc_del, a full set replacing its oldest
//                      entry, a re-put refreshing an entry, mh_* and
//                      mp_seen_hashes evicting; prints "sc unit checks=<n>
//                      fails=<m>"
//   P <k> <raw hex>    admission: every tx of the block but tx k (k >= its
//                      tx count: all) recovered (recover_sender) and kept
//                      (sc_put), as pl_admit and the recovery workers do
//   R <raw hex>        the block's hints from the cache alone: prints
//                      "H hit=<h> miss=<m>" and "N <hints hex> <raw hex>"
//                      (drivers/node_senders.tl's format, a miss's status 1:
//                      the follower recovers it from its own bytes)
//   E <raw hex>        the block finalized: mp_seen evicts its txs
//   J <k> <raw hex>    as P, through a recovery worker's job (TL_SIGALL):
//                      each tx's bytes and hash in a job, its sender
//                      recovered into it, sc_job_mark, sc_job_put
//   X <raw hex>        poisoned jobs: each tx's bytes posted with the next
//                      tx's hash (a peer's claimed hash that is not the
//                      bytes'): sc_job_mark refuses every one, none is kept
//
// other lines pass through. Built from the follower's codec and crypto and
// node/mempool.tl.

const SW_TXS = 1;
const B_TXS = 1;              // import.tl's, for mempool.tl mp_seen

var m_s0: [u8; 8] = " hit=";
var m_s1: [u8; 8] = " miss=";
var m_s2: [u8; 24] = "sc unit fail at check ";
var m_s3: [u8; 16] = "sc unit checks=";
var m_s4: [u8; 8] = " fails=";
var hints: u64;
var w_eof: u64;
var u_n: u64;
var u_bad: u64;
var u_h: u64;
var u_s: u64;
var u_o: u64;
var u_j: u64;                 // a recovery job: propose.tl's layout, 256 header bytes
const U_JPAY = 65536;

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

// The decoded block's tx count (0: not a block, or none).
fn w_decode(n: u64) -> u64 {
    pn = 1;
    codec_err = 0;
    let e = dec_field(K_STRUCT, S_BLOCK, 0, raw, raw + n);
    if e != 0 || rd_end != raw + n {
        return 0;
    }
    let nt = pl[fld(0, SW_TXS)];
    if nt > MAX_TX {
        return 0;
    }
    return nt;
}

fn do_p(skip: u64, n: u64) -> u64 {
    let nt = w_decode(n);
    let txs = fld(0, SW_TXS);
    let k = 0;
    while k < nt fuel MAX_TX {
        if k != skip {
            let t = pv[txs] + k;
            if recover_sender(t, u_s) == 0 {
                mp_tx_hash(t);
                sc_put(mp_hh, u_s, 0, 0, u_s);
            }
        }
        k = k + 1;
    }
    return 0;
}

// Tx t's job: its bytes, posted with the hash of tx ph, its sender
// recovered as rcw_one does, then marked and harvested.
fn j_one(t: u64, ph: u64) -> u64 {
    enc_init();
    enc_tx_2718(t);
    if wp > U_JPAY {
        return 0;
    }
    mem_copy(u_j + 256, wb, wp);
    store64(u_j + 16, wp);
    mp_tx_hash(ph);
    mem_copy(u_j + 96, mp_hh, 32);
    store8(u_j + 56, 0);
    store8(u_j + 57, 0);
    store64(u_j + 24, recover_sender(t, u_j + 32));
    sc_job_mark(u_j);
    return sc_job_put(u_j);
}

fn do_j(skip: u64, n: u64, poison: u64) -> u64 {
    let nt = w_decode(n);
    let txs = fld(0, SW_TXS);
    let k = 0;
    while k < nt fuel MAX_TX {
        if k != skip {
            let ph = pv[txs] + k;
            if poison == 1 {
                ph = pv[txs] + (k + 1) % nt;
                if nt == 1 {
                    ph = pv[txs] + MAX_TX;   // no other tx: an empty slot
                }
            }
            j_one(pv[txs] + k, ph);
        }
        k = k + 1;
    }
    return 0;
}

fn do_r(n: u64) -> u64 {
    let nt = w_decode(n);
    if nt == 0 {
        put('R');
        put(' ');
        put_hex(raw, n);
        put('\n');
        return 0;
    }
    let txs = fld(0, SW_TXS);
    let hit = 0;
    let k = 0;
    while k < nt fuel MAX_TX {
        let o = hints + k * 21;
        let i = 0;
        while i < 21 fuel 21 {
            store8(o + i, 0);
            i = i + 1;
        }
        store8(o, 1);
        mp_tx_hash(pv[txs] + k);
        hit = hit + sc_hint(mp_hh, o);
        k = k + 1;
    }
    put('H');
    put_str(bufaddr(m_s0));
    put_num(hit);
    put_str(bufaddr(m_s1));
    put_num(nt - hit);
    put('\n');
    put('N');
    put(' ');
    put_hex(hints, nt * 21);
    put(' ');
    put_hex(raw, n);
    put('\n');
    return 0;
}

@grant(final) fn do_e(n: u64) -> u64 {
    if w_decode(n) != 0 {
        mp_seen(0);
    }
    return 0;
}

fn put_str(s: u64) -> u64 {
    let i = 0;
    while load8(s + i) != 0 fuel 4096 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn u_ok(c: u64) -> u64 {
    u_n = u_n + 1;
    if c == 0 {
        u_bad = u_bad + 1;
        put_str(bufaddr(m_s2));
        put_num(u_n);
        put('\n');
    }
    return 0;
}

// Hash j of a family sharing its first 8 bytes (one set), sender byte j.
fn u_mk(base: u64, j: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(u_h + i, (base * 31 + i * 7 + 1) & 255);
        i = i + 1;
    }
    store64(u_h + 24, base * 1000 + j + 1);
    i = 0;
    while i < 20 fuel 20 {
        store8(u_s + i, (j + 3) & 255);
        i = i + 1;
    }
    return 0;
}

// 1 when the cache gives hash j of family base with its sender.
fn u_has(base: u64, j: u64) -> u64 {
    u_mk(base, j);
    let e = sc_get(u_h);
    if e == 0 {
        return 0;
    }
    return mem_eq(e + 32, u_s, 20);
}

@grant(final) fn do_u() -> u64 {
    // hit, and a miss for a hash never put
    u_mk(1, 0);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_ok(u_has(1, 0));
    u_ok(u_has(1, 1) == 0);
    u_ok(u_has(2, 0) == 0);
    // the full hash is the key: its last byte flipped misses
    u_mk(1, 0);
    store8(u_h + 31, load8(u_h + 31) ^ 1);
    u_ok(sc_get(u_h) == 0);
    // sc_hint writes a status 0 hint for a hit and leaves a miss's alone
    u_mk(1, 0);
    store8(u_o, 7);
    u_ok(sc_hint(u_h, u_o) == 1 && load8(u_o) == 0 && mem_eq(u_o + 1, u_s, 20) == 1);
    store8(u_h + 31, load8(u_h + 31) ^ 1);
    store8(u_o, 7);
    u_ok(sc_hint(u_h, u_o) == 0 && load8(u_o) == 7);
    // sc_del empties it
    u_mk(1, 0);
    sc_del(u_h);
    u_ok(u_has(1, 0) == 0);
    // one set: SC_WAYS entries fit, one more replaces the oldest
    let j = 0;
    while j < SC_WAYS fuel 64 {
        u_mk(3, j);
        sc_put(u_h, u_s, 0, 0, u_s);
        j = j + 1;
    }
    j = 0;
    let all = 1;
    while j < SC_WAYS fuel 64 {
        if u_has(3, j) == 0 {
            all = 0;
        }
        j = j + 1;
    }
    u_ok(all);
    let r0 = vt_n_sc_repl;
    u_mk(3, SC_WAYS);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_ok(vt_n_sc_repl == r0 + 1);
    u_ok(u_has(3, SC_WAYS));
    u_ok(u_has(3, 0) == 0);
    u_ok(u_has(3, 1));
    // a re-put refreshes entry 1, so the next newcomer replaces entry 2
    u_mk(3, 1);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_mk(3, SC_WAYS + 1);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_ok(u_has(3, 1));
    u_ok(u_has(3, 2) == 0);
    u_ok(u_has(3, SC_WAYS + 1));
    // a deleted way is taken before any live one is replaced
    u_mk(3, 3);
    sc_del(u_h);
    r0 = vt_n_sc_repl;
    u_mk(3, SC_WAYS + 2);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_ok(vt_n_sc_repl == r0);
    u_ok(u_has(3, 1) && u_has(3, SC_WAYS) && u_has(3, SC_WAYS + 1) && u_has(3, SC_WAYS + 2));
    // a hash whose first 8 bytes are zero is never kept
    u_mk(4, 0);
    store64(u_h, 0);
    sc_put(u_h, u_s, 0, 0, u_s);
    u_ok(sc_get(u_h) == 0);
    // kept block hashes: mp_seen_hashes evicts the block's txs once
    let d = arena_alloc(32);
    let i = 0;
    while i < 32 fuel 32 {
        store8(d + i, 200 + i);
        i = i + 1;
    }
    mh_begin(d, 3);
    j = 0;
    while j < 3 fuel 3 {
        u_mk(5, j);
        sc_put(u_h, u_s, 0, 0, u_s);
        mh_put(j, u_h);
        j = j + 1;
    }
    u_ok(mh_find(d) == 0);       // not complete yet
    mh_end();
    u_ok(mh_find(d) != 0);
    u_mk(5, 3);
    sc_put(u_h, u_s, 0, 0, u_s);  // not in the block
    let d0 = vt_n_sc_del;
    u_ok(mp_seen_hashes(d) == 1);
    u_ok(vt_n_sc_del == d0 + 3);
    u_ok(u_has(5, 0) == 0 && u_has(5, 1) == 0 && u_has(5, 2) == 0);
    u_ok(u_has(5, 3));
    u_mk(5, 0);
    u_ok(mp_was_included(u_h) == 1);
    u_ok(mp_seen_hashes(d) == 0);  // used up: the caller decodes the block
    // bounded: the table is SC_SETS * SC_WAYS entries, allocated once
    let t0 = sc_tab;
    i = 0;
    while i < 3 * SC_SETS * SC_WAYS fuel 4194304 {
        store64(u_h, i * 2654435761 + 1);
        sc_put(u_h, u_s, 0, 0, u_s);
        i = i + 1;
    }
    u_ok(sc_tab == t0);
    let live = 0;
    i = 0;
    while i < SC_SETS * SC_WAYS fuel 2097152 {
        if load64(sc_tab + i * SC_SZ) != 0 {
            live = live + 1;
        }
        i = i + 1;
    }
    u_ok(live <= SC_SETS * SC_WAYS);
    // a recovery job's sender is kept only when it recovered one from
    // bytes whose keccak256 is the hash it was posted with
    i = 0;
    while i < 40 fuel 40 {
        store8(u_j + 256 + i, (i * 13 + 5) & 255);
        i = i + 1;
    }
    store64(u_j + 16, 40);
    keccak256(u_j + 256, 40, u_j + 96);
    u_mk(6, 0);
    mem_copy(u_j + 32, u_s, 20);
    store8(u_j + 56, 0);
    store8(u_j + 57, 0);
    store64(u_j + 24, 2);
    sc_job_mark(u_j);
    u_ok(load8(u_j + 59) == 1 && sc_job_put(u_j) == 0 && sc_get(u_j + 96) == 0);   // no sender recovered
    store64(u_j + 24, 0);
    store8(u_j + 256 + 7, load8(u_j + 256 + 7) ^ 1);
    let jb0 = vt_n_sc_jbad;
    sc_job_mark(u_j);
    u_ok(load8(u_j + 59) == 0 && sc_job_put(u_j) == 0 && sc_get(u_j + 96) == 0 && vt_n_sc_jbad == jb0 + 1);   // bytes not the hash's
    store8(u_j + 256 + 7, load8(u_j + 256 + 7) ^ 1);
    sc_job_mark(u_j);
    u_ok(load8(u_j + 59) == 1 && sc_job_put(u_j) == 1);
    let je = sc_get(u_j + 96);
    u_ok(je != 0 && mem_eq(je + 32, u_s, 20) == 1);
    put_str(bufaddr(m_s3));
    put_num(u_n);
    put_str(bufaddr(m_s4));
    put_num(u_bad);
    put('\n');
    return 0;
}

fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    tmp = arena_alloc(64);
    hints = arena_alloc(MAX_TX * 21);
    u_h = arena_alloc(32);
    u_s = arena_alloc(32);
    u_o = arena_alloc(32);
    u_j = arena_alloc(256 + U_JPAY);
    mp_enable();
    while 1 fuel 1000000000 {
        skip_sp();
        let e = w_line();
        if e > in_len {
            break;
        }
        let c = inb[ip];
        if c == 'U' {
            ip = e;
            do_u();
        } else if c == 'P' {
            ip = ip + 1;
            skip_sp();
            let k = get_dec();
            skip_sp();
            let n = get_hex(raw);
            ip = e;
            do_p(k, n);
        } else if c == 'J' {
            ip = ip + 1;
            skip_sp();
            let k = get_dec();
            skip_sp();
            let n = get_hex(raw);
            ip = e;
            do_j(k, n, 0);
        } else if c == 'X' {
            ip = ip + 1;
            skip_sp();
            let n = get_hex(raw);
            ip = e;
            do_j(MAX_TX, n, 1);
        } else if c == 'R' {
            ip = ip + 1;
            let n = get_hex(raw);
            ip = e;
            do_r(n);
        } else if c == 'E' {
            ip = ip + 1;
            let n = get_hex(raw);
            ip = e;
            do_e(n);
        } else {
            while ip < e fuel IN_CAP {
                put(inb[ip]);
                ip = ip + 1;
            }
            put('\n');
        }
        flush();
    }
    flush();
    return 0;
}
@legacy;
