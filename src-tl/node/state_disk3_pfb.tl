// state_disk3_pfb.tl: disk3's cold-read prefetch, the backend side
// (docs/ENGINE.md 3 item 2, docs/engine/disk3.md section 5), prefix d3pf_.
// Once a block's transactions are known (node/import.tl's imp_execute1
// publishes them, hd_hx_t0 / hd_hx_n, and its senders right before
// state_begin_block, for built and verified blocks alike), disk3's
// bk_state_begin_block calls d3pf_block (node/state_disk3_pftx.tl), and
// d3pf_txs derives the keys each will read (node/state_disk3_pf.tl's v3k_*, from the fields
// node/state_disk3_pftx.tl reads), drops the keys the record table
// (store/v3_rt.tl) already holds, adds each slot's owner account, reads the
// rest in one store/v3_pf.tl batch (one keccak256_many, delta layers
// without IO, each page once in one io_uring batch) and fills the table:
// accounts first (node/state_disk3.tl's d3_afill_rec, the miss path's own
// fill), then slots (d3_scold: the miss path's rule for when a slot is
// read from the store at all, then v3t_sfill).
// A prefetch never changes a result, only when a read happens: v3p_run
// answers each key as v2_account / v2_slot would at that moment, a key the
// table does not hold has no version on any path (every write makes an
// entry), and v2's committed state moves only at a commit, which updates
// the entries it wrote. tests/node/state_disk3/run.sh runs its workload
// with TL_V3_PF=1 (src-tl/tests/d3pf_front.tl prefetches before every
// block) and compares it with STATE_FILES=full.
// Knob: TL_V3_PF: 0 off (the default until a bench box measures it), 1
// on, 2 on with a stats line, 3 off with the stats line (the misses
// without it); 8 is tests/node/state_disk3's canary (prefetched slots
// filled zero).
// Counters (d3pf_stat): blocks, keys derived, keys held, accounts and
// slots filled, keys over a batch's capacity, slots whose owner was not
// in the table; the execution-time misses are node/state_disk3.tl's
// d3_n_fills_a / d3_n_fills_s (d3_stat 3 and 4). TL_V3_PF=2 or 3 prints
// them after each of the first 16 blocks, then every 64 (stdout, as the
// backend's other lines): "state_disk3:
// pf blocks .. keys .. held .. filled a/s .. misses a/s .. pages .. ios ..
// over ..", over the keys a full list or batch dropped.

const D3PF_FLUSH = 16128;          // V3K_CAP - 256: a batch is read before the list fills
const D3PF_EVERY = 64;             // blocks between two stats lines
const D3PF_KAB = 327680;           // V3K_CAP * 20: the list's addresses, packed
const D3PF_KSB = 851968;           // V3K_CAP * 52: its slot keys (addr | slot)
const D3PF_OB = 131072;            // V3K_CAP * 8: a probe's answer per key

var d3pf_ready: u64;
var d3pf_bready: u64;
var d3pf_ka: u64;                  // D3PF_KAB
var d3pf_ks: u64;                  // D3PF_KSB
var d3pf_oa: u64;                  // D3PF_OB
var d3pf_os: u64;                  // D3PF_OB
var d3pf_on: u64;
var d3pf_blocks: u64;
var d3pf_keys: u64;
var d3pf_held: u64;
var d3pf_fa: u64;
var d3pf_fs: u64;
var d3pf_over: u64;
var d3pf_noacct: u64;
var d3pf_v: [u8; 32];
var d3pf_w: [u8; 64];
var d3pf_h: [u8; 32];
var d3pf_key: [u8; 16] = "TL_V3_PF=";
var d3pf_m: [u8; 24] = "state_disk3: pf blocks ";
var d3pf_m1: [u8; 8] = " keys ";
var d3pf_m2: [u8; 8] = " held ";
var d3pf_m3: [u8; 16] = " filled a/s ";
var d3pf_m4: [u8; 16] = " misses a/s ";
var d3pf_m5: [u8; 8] = " pages ";
var d3pf_m6: [u8; 8] = " ios ";
var d3pf_m7: [u8; 8] = "/";
var d3pf_m8: [u8; 8] = "\n";
var d3pf_m9: [u8; 8] = " over ";

// Read once (the canary value 8 too).
@once fn d3pf_init() -> u64 {
    if d3pf_ready == 1 {
        return 0;
    }
    d3pf_on = d3_env_num(bufaddr(d3pf_key), 9, 0, 0);
    d3pf_ready = 1;
    return 0;
}

// The batched probes' buffers (store/v3_rt.tl's v3t_afind_many /
// v3t_sfind_many take packed keys).
@once fn d3pf_bufs() -> u64 {
    if d3pf_bready == 1 {
        return 0;
    }
    d3pf_ka = mpt_block(D3PF_KAB, 1);
    d3pf_ks = mpt_block(D3PF_KSB, 1);
    d3pf_oa = mpt_block(D3PF_OB, 1);
    d3pf_os = mpt_block(D3PF_OB, 1);
    d3pf_bready = 1;
    return 0;
}

@span(return, D3PF_KAB) fn d3pf_kap() -> u64 {
    if d3pf_ka == 0 {
        exit(V3K_HALT);
    }
    return mpt_sl(d3pf_ka, D3PF_KAB, 0, D3PF_KAB);
}

@span(return, D3PF_KSB) fn d3pf_ksp() -> u64 {
    if d3pf_ks == 0 {
        exit(V3K_HALT);
    }
    return mpt_sl(d3pf_ks, D3PF_KSB, 0, D3PF_KSB);
}

@span(return, D3PF_OB) fn d3pf_oap() -> u64 {
    if d3pf_oa == 0 {
        exit(V3K_HALT);
    }
    return mpt_sl(d3pf_oa, D3PF_OB, 0, D3PF_OB);
}

@span(return, D3PF_OB) fn d3pf_osp() -> u64 {
    if d3pf_os == 0 {
        exit(V3K_HALT);
    }
    return mpt_sl(d3pf_os, D3PF_OB, 0, D3PF_OB);
}

// The list's first n keys probed in two batches (accounts, slots): their
// entries into d3pf_oa / d3pf_os in list order, kind by kind.
fn d3pf_probe(n: u64) -> u64 {
    d3pf_bufs();
    let na = 0;
    let ns = 0;
    let i = 0;
    while i < n && i < V3K_CAP fuel V3K_CAP {
        let e = v3k_ep(i);
        if pf_r64(e, V3K_E, 0) == 1 {
            if na < V3K_CAP {
                rlp_copy_from(d3pf_kap(), D3PF_KAB, na * 20, e, V3K_E, 8, 20);
                na = na + 1;
            }
        } else if ns < V3K_CAP {
            rlp_copy_from(d3pf_ksp(), D3PF_KSB, ns * 52, e, V3K_E, 8, 20);
            rlp_copy_from(d3pf_ksp(), D3PF_KSB, ns * 52 + 20, e, V3K_E, 32, 32);
            ns = ns + 1;
        }
        i = i + 1;
    }
    if na > 0 {
        v3t_afind_many(d3pf_kap(), na * 20, d3pf_oap(), D3PF_OB);
    }
    if ns > 0 {
        v3t_sfind_many(d3pf_ksp(), ns * 52, d3pf_osp(), D3PF_OB);
    }
    return 0;
}

// 1 when this process may fill the table: the store's owner (the record
// table is shared memory, one writer), with a store open.
fn d3pf_may() -> u64 {
    if d3_store == 1 && d3_getpid() == d3_pid {
        return 1;
    }
    return 0;
}

// At store open (node/state_disk3.tl's sb_store_load, before the block
// path runs): with the prefetch on, this process's batched reads set up
// (store/v2_file_batch.tl's page list and io_uring ring), since the block
// path may not map memory (a @run path, tl0c error 61) and reads by pread
// without them.
fn d3pf_open() -> u64 {
    d3pf_init();
    if d3pf_on == 0 || d3pf_on == 3 {
        return 0;
    }
    v3p_init();
    v3k_init();
    d3pf_bufs();
    return v2d_batch_open();
}

// v3k's list read and filled: the keys the table does not hold (each
// slot's owner account added), in one v3p batch; accounts filled first,
// then slots. Leaves the list as it was, owners appended.
fn d3_prefetch() -> u64 {
    d3_init();
    if d3pf_may() == 0 {
        return 0;
    }
    v3p_reset();
    let z = bufaddr(d3pf_v);
    // the list's keys probed in batches; owners appended below one by one
    let n0 = v3k_n;
    d3pf_probe(n0);
    let ia = 0;
    let is = 0;
    let i = 0;
    while i < v3k_n && i < V3K_CAP fuel V3K_CAP {
        let e = v3k_ep(i);
        let addr = mpt_sl(e, V3K_E, 8, 20);
        let got = V3P_NONE;
        d3pf_keys = wadd(d3pf_keys, 1);
        if pf_r64(e, V3K_E, 0) == 1 {
            let ha = 0;
            if i < n0 && ia < V3K_CAP {
                ha = pf_r64(d3pf_oap(), D3PF_OB, ia * 8);
                ia = ia + 1;
            } else {
                ha = v3t_afind(addr);
            }
            if ha != 0 {
                d3pf_held = wadd(d3pf_held, 1);
                got = 0;
            } else {
                got = v3p_acct(addr);
            }
        } else {
            let slot = mpt_sl(e, V3K_E, 32, 32);
            let hs = 0;
            if i < n0 && is < V3K_CAP {
                hs = pf_r64(d3pf_osp(), D3PF_OB, is * 8);
                is = is + 1;
            } else {
                hs = v3t_sfind(addr, slot);
            }
            if hs != 0 {
                d3pf_held = wadd(d3pf_held, 1);
                got = 0;
            } else {
                // the owner first, as d3_slot fills it (later in the list)
                v3t_z32(z, 32, 0);
                v3k_add(1, addr, z);
                got = v3p_slotk(addr, slot);
            }
        }
        if got == V3P_NONE {
            d3pf_over = wadd(d3pf_over, 1);
        }
        i = i + 1;
    }
    let m = v3p_count();
    if m == 0 {
        return 0;
    }
    v3p_run();
    let j = 0;
    while j < m && j < V3P_CAP fuel V3P_CAP {
        if v3p_kind(j) == V3P_ACCT {
            let a20 = v3p_addrp(j);
            if v3t_afind(a20) == 0 {
                d3_afill_rec(a20, v3p_out_acct(j, d3_v2rec()));
                d3pf_fa = wadd(d3pf_fa, 1);
            }
        }
        j = j + 1;
    }
    j = 0;
    while j < m && j < V3P_CAP fuel V3P_CAP {
        if v3p_kind(j) == V3P_SLOT {
            let s20 = v3p_addrp(j);
            let s32 = v3p_slotp(j);
            if v3t_sfind(s20, s32) == 0 {
                let a = v3t_afind(s20);
                if a == 0 {
                    // evicted since (a tiny budget): the miss path reads it
                    d3pf_noacct = wadd(d3pf_noacct, 1);
                } else {
                    v3t_z32(z, 32, 0);
                    // the canary (TL_V3_PF=8, tests/node/state_disk3) drops
                    // the store's value
                    if d3_scold(a) == 1 && d3pf_on != 8 {
                        // as d3_slot answers a miss: the expiring-nonce
                        // ring and seen set first (node/state_disk3_hot.tl)
                        if d3h_answer(s20, s32, z) == 0 {
                            v3p_out_slot(j, z);
                        }
                    }
                    v3t_sfill(a, s20, s32, z);
                    d3pf_fs = wadd(d3pf_fs, 1);
                }
            }
        }
        j = j + 1;
    }
    return m;
}

@trusted("senders is node/import.tl's imp_senders (arena_alloc(IMP_MAX_TX * 32), 32 bytes a tx) the seam passes, and k < n <= IMP_MAX_TX its transaction, so senders + 32 * k maps 32 bytes (the address in its first 20)") @span(return, 20) fn d3pf_snd(senders: u64, k: u64) -> u64 {
    return senders + 32 * k;
}

@trusted("need is node/import.tl's imp_px_need (arena_alloc(IMP_MAX_TX), a byte a tx) the seam passes when nonzero, and k < n <= IMP_MAX_TX its transaction, so need + k maps a byte") @span(return, 1) fn d3pf_need(need: u64, k: u64) -> u64 {
    return need + k;
}

// The nonce precompile's ring pointer (slot 3) as the open block reads it.
fn d3pf_ring_ptr() -> u64 {
    let w = bufaddr(d3pf_w);
    pf_zero(w, 64);
    pf_w8(w, 64, 31, 3);
    let nn = bufaddr(v3k_a);
    pf_zero(nn, 32);
    rlp_copy_from(nn, 32, 0, v3k_nonce(), 20, 0, 20);
    bk_state_sload(mpt_sl(nn, 32, 0, 20), mpt_sl(w, 64, 0, 32), mpt_sl(w, 64, 32, 32));
    let ptr = 0;
    let j = 56;
    while j < 64 fuel 8 {
        ptr = (ptr << 8) | pf_r8(w, 64, j);
        j = j + 1;
    }
    return ptr;
}

fn d3pf_line() -> u64 {
    d3_say(bufaddr(d3pf_m), 24);
    put_num(d3pf_blocks);
    d3_say(bufaddr(d3pf_m1), 8);
    put_num(d3pf_keys);
    d3_say(bufaddr(d3pf_m2), 8);
    put_num(d3pf_held);
    d3_say(bufaddr(d3pf_m3), 16);
    put_num(d3pf_fa);
    d3_say(bufaddr(d3pf_m7), 8);
    put_num(d3pf_fs);
    d3_say(bufaddr(d3pf_m4), 16);
    put_num(d3_n_fills_a);
    d3_say(bufaddr(d3pf_m7), 8);
    put_num(d3_n_fills_s);
    d3_say(bufaddr(d3pf_m5), 8);
    put_num(v3p_pfstat(3));
    d3_say(bufaddr(d3pf_m6), 8);
    put_num(v3p_pfstat(6));
    d3_say(bufaddr(d3pf_m9), 8);
    put_num(wadd(d3pf_over, v3k_misses));
    d3_say(bufaddr(d3pf_m8), 8);
    return 0;
}

// With TL_V3_PF 2 or 3 the stats line: after each of the first 16 blocks,
// then every D3PF_EVERY.
fn d3pf_tick() -> u64 {
    d3pf_blocks = wadd(d3pf_blocks, 1);
    if d3pf_on >= 2 && (d3pf_blocks <= 16 || d3pf_blocks % D3PF_EVERY == 0) {
        d3pf_line();
    }
    return 0;
}

// The block's n transactions from pool slot t0 (node/state_disk3_pftx.tl's
// d3pf_block, from bk_state_begin_block), their senders (32 bytes each),
// need (0, or a byte per tx, 1 while a worker still recovers its sender:
// no sender to derive from yet) and the block's beneficiary.
@span(coinbase, 20) fn d3pf_txs(t0: u64, n: u64, senders: u64, need: u64, coinbase: u64) -> u64 {
    d3_init();
    d3pf_init();
    if d3pf_on == 0 || d3pf_may() == 0 || senders == 0 || n > 65536 {
        return 0;
    }
    if d3pf_on == 3 {
        return d3pf_tick();
    }
    // the ring and seen set held resident (node/state_disk3_hot.tl answers
    // their misses without IO): their keys are not read ahead
    v3k_nres = 0;
    if d3h_st == 1 {
        v3k_nres = 1;
    }
    v3k_reset();
    v3k_block_fees(coinbase, v3k_c20(0x20c00000, 0));
    let ne = 0;
    let k = 0;
    while k < n && k < 65536 fuel 65536 {
        if need == 0 || pf_r8(d3pf_need(need, k), 1, 0) == 0 {
            let tx = wadd(t0, k);
            if v3k_from_tx(tx, d3pf_snd(senders, k)) == 1 {
                ne = wadd(ne, 1);
                if v3k_nres == 0 {
                    if v3k_exph(tx, d3pf_snd(senders, k), bufaddr(d3pf_h)) == 1 {
                        v3k_expiring(bufaddr(d3pf_h));
                    }
                }
            }
        }
        if v3k_n >= D3PF_FLUSH {
            d3_prefetch();
            v3k_reset();
        }
        k = k + 1;
    }
    // the ring slots this block's expiring nonces take (one key each), in
    // chunks that leave the list room for the owners d3_prefetch adds
    if ne > 0 {
        let ptr = d3pf_ring_ptr();
        let done = 0;
        let it = 0;
        while done < ne && it < 64 fuel 64 {
            if v3k_n + 512 > V3K_CAP {
                d3_prefetch();
                v3k_reset();
            }
            let room = 0;
            if v3k_n + 512 <= V3K_CAP {
                room = V3K_CAP - 512 - v3k_n;
            }
            let c = ne - done;
            if c > room {
                c = room;
            }
            v3k_ring(wadd(ptr, done), c);
            done = wadd(done, c);
            it = it + 1;
        }
    }
    if v3k_n + 512 > V3K_CAP {
        d3_prefetch();
        v3k_reset();
    }
    v3k_block_accounts();
    d3_prefetch();
    v3k_reset();
    return d3pf_tick();
}

// Counters: 0 blocks, 1 keys, 2 held, 3 accounts filled, 4 slots filled,
// 5 over capacity, 6 owner missing.
@total fn d3pf_stat(i: u64) -> u64 {
    if i == 0 {
        return d3pf_blocks;
    }
    if i == 1 {
        return d3pf_keys;
    }
    if i == 2 {
        return d3pf_held;
    }
    if i == 3 {
        return d3pf_fa;
    }
    if i == 4 {
        return d3pf_fs;
    }
    if i == 5 {
        return d3pf_over;
    }
    return d3pf_noacct;
}
