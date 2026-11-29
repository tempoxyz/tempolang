// state_disk3_nx.tl: the block's expiring-nonce slots answered ahead, in
// one batch at block begin (prefix d3n_), from the handler's replay hashes
// (node/handler_ft.tl hd_ftk_block: every 0x76 transaction's seen slot,
// hashed before the block runs) and the resident ring and seen set
// (node/state_disk3_hot.tl). Linked where the handler is, beside
// node/state_disk3_pftx.tl, whose d3pf_block calls d3n_collect at the
// block's begin (node/sources.sh).
//
// While the ring and seen set are held (d3h_st 1, in the process that
// answers from them), an expiring-nonce transaction misses the record
// table up to three times: seen[its hash] (new: zero), ring[ptr] and, when
// that holds a hash, seen[that hash]. d3h_answer answers each miss alone
// (a keccak of the slot and a probe of the seen table, the ring's predicted
// slot hashed and compared, then a fill), between the transaction's other
// work. Here the block's keys are known first: the seen slots from hd_ftk's
// records, the ring slots from the pointer as the open block reads it (one
// slot a transaction from there), the evicted hashes' seen slots from the
// ring's values. They are hashed D3N_B at a time (keccak256_many), their
// seen-table cells prefetched ahead, and each key the record table does
// not hold is filled with its finalized value, the answer d3h_answer gives
// its miss:
//   - seen[h] for any hash h: the seen table's value, else zero (seen[h] is
//     nonzero only while h is in the ring, and the table names every
//     nonzero one);
//   - ring[i]: the ring's value at i.
// A key the table holds (a pending block wrote it, or it is resident) is
// left as it is. A key no transaction ends up reading (one whose
// transaction fails first, a ring slot past an older fork's capacity) is
// a fill of its finalized value, as an admission prefetch's. The
// transactions then find all of them resident: no miss, no d3h_answer.
// TL_D3X=0 turns it off, 2 also prints its counts every 64 blocks;
// TL_D3H_CHECK=1 reads every answer from the store too (a difference
// halts, 75).

const D3N_B = 256;                 // messages a keccak256_many call
const D3N_MAX = 16384;             // keys a block (the rest miss as before)
const D3N_SB = 524288;             // D3N_MAX * 32
const D3N_MB = 16384;              // D3N_B * 64
const D3N_ARB = 6144;               // srcs, lens, dsts: D3N_B words each
const D3N_PF = 8;                  // seen-table cells prefetched ahead

var d3n_ready: u64;
var d3n_on: u64;
var d3n_key: [u8; 16] = "TL_D3X=";
var d3n_s: [u8; 524288];           // the keys (32 bytes each)
var d3n_h: [u8; 524288];           // their seen-table keys: keccak of each
var d3n_o: [u8; 524288];           // the evicted hashes (ring values)
var d3n_m: [u8; 16384];            // messages: 64 bytes each
var d3n_a: [u8; 6144];
var d3n_v: [u8; 32];
var d3n_c: [u8; 32];
var d3n_blocks: u64;
var d3n_nk: u64;                   // keys looked at
var d3n_nh: u64;                   // of them held already
var d3n_nf: u64;                   // filled
var d3n_l: [u8; 40] = "state_disk3: nonce ahead blocks ";
var d3n_l1: [u8; 8] = " keys ";
var d3n_l2: [u8; 8] = " held ";
var d3n_l3: [u8; 8] = " filled ";
var d3n_l4: [u8; 8] = "\n";

@once fn d3n_init() -> u64 {
    if d3n_ready == 1 {
        return 0;
    }
    d3n_on = d3_env_num(bufaddr(d3n_key), 7, 1, 0);
    d3n_ready = 1;
    return 0;
}

// Transaction tx (a decoded pool slot) is a 0x76 with an expiring nonce
// (nonce key all 0xff bytes, as node/state_disk3_pftx.tl's v3k_from_tx
// reads it): 1, else 0.
fn d3n_exp(tx: u64) -> u64 {
    if tx >= POOL {
        return 0;
    }
    if pool_k(tx) != K_TX {
        return 0;
    }
    if TxType(pool_o(tx)) != TxType.Tempo {
        return 0;
    }
    let nk = fld(pool_v(tx), 6);
    if pool_l(nk) != 32 {
        return 0;
    }
    let p = pool_span(nk, 32);
    let i = 0;
    while i < 32 fuel 32 {
        if pf_r8(p, 32, i) != 255 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// The block of n transactions from pool slot t0 (d3pf_block): the seen
// slots hd_ftk_block hashed for its expiring-nonce transactions, then the
// batch.
fn d3n_collect(t0: u64, n: u64) -> u64 {
    d3n_init();
    if d3n_on == 0 || d3h_st != 1 || n > 65536 {
        return 0;
    }
    let s = bufaddr(d3n_s);
    let m = 0;
    let k = 0;
    while k < n && m < D3N_MAX fuel 65536 {
        if d3n_exp(wadd(t0, k)) == 1 {
            if hd_ftk_seen_k(k, mpt_sl(s, D3N_SB, 32 * m, 32)) == 1 {
                m = m + 1;
            }
        }
        k = k + 1;
    }
    return d3n_block(m);
}

// keccak256_many of the messages its arrays name: the first m.
@pre(m <= D3N_B) fn d3n_run(m: u64) -> u64 {
    if m > 0 {
        let a = bufaddr(d3n_a);
        keccak256_many(m, a, a + 8 * D3N_B, a + 16 * D3N_B);
    }
    return 0;
}

// Message k of the next keccak256_many call: len bytes at src, its digest
// to dst.
@pre(k < D3N_B) fn d3n_msg(k: u64, src: u64, len: u64, dst: u64) -> u64 {
    let a = bufaddr(d3n_a);
    pf_w64(a, D3N_ARB, 8 * k, src);
    pf_w64(a, D3N_ARB, 8 * (D3N_B + k), len);
    pf_w64(a, D3N_ARB, 8 * (2 * D3N_B + k), dst);
    return 0;
}

// The seen table's keys (d3n_h) of the n slots in d3n_s: keccak of each.
@pre(n <= D3N_MAX) fn d3n_hash_s(n: u64) -> u64 {
    let s = bufaddr(d3n_s);
    let h = bufaddr(d3n_h);
    let m = 0;
    let i = 0;
    while i < n fuel D3N_MAX {
        if m >= D3N_B {
            d3n_run(D3N_B);
            m = 0;
        }
        d3n_msg(m, mpt_sl(s, D3N_SB, 32 * i, 32), 32, mpt_sl(h, D3N_SB, 32 * i, 32));
        m = m + 1;
        i = i + 1;
    }
    return d3n_run(m);
}

// The n ring slots from index ptr into d3n_s (those below the capacity):
// keccak(pad32(i) . pad32(2)).
@pre(n <= D3N_MAX && ptr < D3H_CAP) fn d3n_hash_ring(ptr: u64, n: u64) -> u64 {
    let s = bufaddr(d3n_s);
    let mb = bufaddr(d3n_m);
    let m = 0;
    let i = 0;
    while i < n && ptr + i < D3H_CAP fuel D3N_MAX {
        if m >= D3N_B {
            d3n_run(D3N_B);
            m = 0;
        }
        let q = mpt_sl(mb, D3N_MB, 64 * m, 64);
        pf_zero(q, 64);
        d3h_put64be(mpt_sl(q, 64, 24, 8), ptr + i);
        d3h_put64be(mpt_sl(q, 64, 56, 8), 2);
        d3n_msg(m, q, 64, mpt_sl(s, D3N_SB, 32 * i, 32));
        m = m + 1;
        i = i + 1;
    }
    return d3n_run(m);
}

// The seen slots of the n hashes in d3n_o into d3n_s: keccak(h . pad32(1)).
@pre(n <= D3N_MAX) fn d3n_hash_old(n: u64) -> u64 {
    let s = bufaddr(d3n_s);
    let o = bufaddr(d3n_o);
    let mb = bufaddr(d3n_m);
    let m = 0;
    let i = 0;
    while i < n fuel D3N_MAX {
        if m >= D3N_B {
            d3n_run(D3N_B);
            m = 0;
        }
        let q = mpt_sl(mb, D3N_MB, 64 * m, 64);
        pf_zero(q, 64);
        v3t_cp32(q, 64, 0, mpt_sl(o, D3N_SB, 32 * i, 32), 32, 0);
        d3h_put64be(mpt_sl(q, 64, 56, 8), 1);
        d3n_msg(m, q, 64, mpt_sl(s, D3N_SB, 32 * i, 32));
        m = m + 1;
        i = i + 1;
    }
    return d3n_run(m);
}

// The seen table's cell of key hk (its home cell), prefetched.
@span(hk, 32) fn d3n_pf(hk: u64) -> u64 {
    let cap = D3H_QB / V2Q_E;
    let i = pf_r64(hk, 32, 0) & (cap - 1);
    prefetch(mpt_sl(d3h_q(), D3H_QB, i * V2Q_E, V2Q_E));
    return 0;
}

// Key slot of the nonce precompile (account entry a, address addr): its
// finalized value v filled into the record table unless it holds it.
// 1 filled, 0 held.
@span(addr, 20, slot, 32, v, 32) fn d3n_fill(a: u64, addr: u64, slot: u64, v: u64) -> u64 {
    d3n_nk = wadd(d3n_nk, 1);
    if v3t_sfind(addr, slot) != 0 {
        d3n_nh = wadd(d3n_nh, 1);
        return 0;
    }
    if d3h_check == 1 {
        let c = bufaddr(d3n_c);
        v3t_z32(c, 32, 0);
        v2_slot(addr, slot, c);
        if v3t_eq32(c, 32, 0, v, 32, 0) == 0 {
            exit(75);
        }
    }
    v3t_sfill(v3t_own(D3_O_NX), a, addr, slot, v);
    d3n_nf = wadd(d3n_nf, 1);
    return 1;
}

// The m seen slots in d3n_s (their seen-table keys in d3n_h): each filled
// with the table's value, else zero.
@span(addr, 20) @pre(m <= D3N_MAX) fn d3n_seen(a: u64, addr: u64, m: u64) -> u64 {
    let s = bufaddr(d3n_s);
    let h = bufaddr(d3n_h);
    let v = bufaddr(d3n_v);
    let i = 0;
    while i < m && i < D3N_PF fuel D3N_PF {
        d3n_pf(mpt_sl(h, D3N_SB, 32 * i, 32));
        i = i + 1;
    }
    i = 0;
    while i < m fuel D3N_MAX {
        if i + D3N_PF < m {
            d3n_pf(mpt_sl(h, D3N_SB, 32 * (i + D3N_PF), 32));
        }
        let j = v2q_get(d3h_q(), D3H_QB, mpt_sl(h, D3N_SB, 32 * i, 32));
        if j != V2_NONE && j < D3H_CAP {
            v3t_cp32(v, 32, 0, d3h_svv(j), 32, 0);
        } else {
            v3t_z32(v, 32, 0);
        }
        d3n_fill(a, addr, mpt_sl(s, D3N_SB, 32 * i, 32), v);
        i = i + 1;
    }
    return 0;
}

// The batch of the m seen slots in d3n_s.
fn d3n_block(m: u64) -> u64 {
    if m == 0 || m > D3N_MAX || d3h_st != 1 || st_fork_rd == 3 || d3_store != 1 {
        return 0;
    }
    if d3_getpid() != d3h_pid {
        return 0;
    }
    let addr = mpt_sl(bufaddr(d3h_naddr), 32, 0, 20);
    let a = d3_acct(addr);
    if d3_scold(a) == 0 {
        return 0;                  // no committed storage: every miss is zero, at no cost
    }
    // this block's new hashes' seen slots
    d3n_hash_s(m);
    d3n_seen(a, addr, m);
    // the ring slots its transactions take, from the pointer on, and the
    // seen slots of the hashes they evict
    let ptr = d3pf_ring_ptr();
    if ptr >= D3H_CAP {
        return 0;
    }
    d3n_hash_ring(ptr, m);
    let s = bufaddr(d3n_s);
    let o = bufaddr(d3n_o);
    let no = 0;
    let i = 0;
    while i < m && ptr + i < D3H_CAP fuel D3N_MAX {
        let rv = d3h_rv(ptr + i);
        if d3n_fill(a, addr, mpt_sl(s, D3N_SB, 32 * i, 32), rv) == 1 {
            if v3t_zero(rv) == 0 && no < i + 1 {
                v3t_cp32(o, D3N_SB, 32 * no, rv, 32, 0);
                no = no + 1;
            }
        }
        i = i + 1;
    }
    let nn = no;
    if nn > 0 && nn <= D3N_MAX {
        d3n_hash_old(nn);
        d3n_hash_s(nn);
        d3n_seen(a, addr, nn);
    }
    d3n_blocks = wadd(d3n_blocks, 1);
    if d3n_on == 2 && (d3n_blocks % 64 == 1) {
        d3_say(bufaddr(d3n_l), 40);
        put_num(d3n_blocks);
        d3_say(bufaddr(d3n_l1), 8);
        put_num(d3n_nk);
        d3_say(bufaddr(d3n_l2), 8);
        put_num(d3n_nh);
        d3_say(bufaddr(d3n_l3), 8);
        put_num(d3n_nf);
        d3_say(bufaddr(d3n_l4), 8);
    }
    return m;
}
