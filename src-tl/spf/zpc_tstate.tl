// SPF zone precompiles: TempoState (zones crates/precompiles/src/
// tempo_state.rs): the finalized Tempo checkpoint on the zone.
// Layout (0x1c00..00): 0 tempo_block_hash, 1 tempo_block_number u64.

var zts_w: u64;
var zts_hdr: u64;        // header record (header.tl)
var zts_res: u64;

fn zts_init() -> u64 {
    zts_w = arena_alloc(32 * 8);
    zts_hdr = sh_new();
    zts_tab = arena_alloc(16 * 1024);
    return 0;
}

fn zts_tw(k: u64) -> u64 {
    return zts_w + 32 * k;
}

fn zts_addr(d: u64) -> u64 {
    return zc_addr3(d, 0x1c000000, 0, 0);
}

// tempo_block_number read (u64 in a full slot) into out.
fn zts_number(out: u64) -> u64 {
    let a = zts_tw(0);
    zts_addr(a);
    let v = zts_tw(1);
    let r = zs_sload64(a, 1, v);
    if r != 0 {
        return r;
    }
    if w_fits64(v) == 0 {
        return zq_overflow();
    }
    store64(out, load64(v));
    return 0;
}

fn zts_hash(out: u64) -> u64 {
    let a = zts_tw(0);
    zts_addr(a);
    return zs_sload64(a, 0, out);
}

fn zts_write(hash: u64, number: u64) -> u64 {
    let a = zts_tw(0);
    zts_addr(a);
    let r = zs_sstore64(a, 0, hash);
    if r != 0 {
        return r;
    }
    let v = zts_tw(2);
    w_set64(v, number);
    let a2 = zts_tw(0);
    zts_addr(a2);
    return zs_sstore64(a2, 1, v);
}

// TempoStateError reverts.
fn zts_err(sel: u64) -> u64 {
    return zq_sel(sel);
}

// finalize_checkpoints(l1, headers): headers given as a pair table
// (addr, len) * nh. Returns 0 or a ZQ_* kind.
fn zts_finalize(tab: u64, nh: u64) -> u64 {
    if nh == 0 || nh > 1024 {
        return zts_err(0x5787a550);        // InvalidRlpData
    }
    let nv = zts_tw(3);
    let r = zts_number(nv);
    if r != 0 {
        return r;
    }
    let initial = load64(nv);
    let prev_num = initial;
    let prev_hash = zts_tw(4);
    let r1 = zts_hash(prev_hash);
    if r1 != 0 {
        return r1;
    }
    if w_is_zero(prev_hash) {
        return zts_err(0x591c8367);        // InvalidParentHash
    }
    let sr = zts_tw(5);
    w_zero(sr);
    let fts = 0;
    let fms = 0;
    let i = 0;
    while i < nh fuel 1024 {
        let ha = load64(tab + 16 * i);
        let hl = load64(tab + 16 * i + 8);
        zc_bzero(zts_hdr, SH_SIZE);
        if sh_decode(ha, hl, zts_hdr) != 0 {
            return zts_err(0x5787a550);
        }
        let ph = zts_tw(6);
        w_from_be(ph, zts_hdr + SH_PARENT_HASH, 0, 32);
        if w_eq(ph, prev_hash) == 0 {
            return zts_err(0x591c8367);
        }
        let num = load64(zts_hdr + SH_NUMBER);
        if prev_num == ZC_MAX || prev_num + 1 != num {
            return zts_err(0x4e47846c);    // InvalidBlockNumber
        }
        zc_keccak_w(prev_hash, ha, hl);
        prev_num = num;
        w_from_be(sr, zts_hdr + SH_STATE_ROOT, 0, 32);
        fts = load64(zts_hdr + SH_TIMESTAMP);
        fms = load64(zts_hdr + SH_MILLIS);
        i = i + 1;
    }
    // zone timestamp_millis >= final timestamp * 1000 + millis (saturating U256: no overflow for u64 inputs)
    if zts_millis_lt(zc_timestamp(), zc_millis_part(), fts, fms) {
        return zts_err(0xb7d09497);        // InvalidTimestamp
    }
    let ra = zl_advance(initial, prev_num);
    if ra != 0 {
        return ra;
    }
    let hw = zts_tw(7);
    w_copy(hw, prev_hash);
    let srw = zts_tw(5);
    let r2 = zts_write(hw, prev_num);
    if r2 != 0 {
        return r2;
    }
    // TempoBlockFinalized(bytes32 indexed blockHash, uint64 indexed blockNumber, bytes32 stateRoot)
    let tb = zc_b;
    zc_be32c(tb, 0xdd85219569c3c880, 0xf014955916f426d1, 0xca039714b59ce33e, 0x24f151f155ac26b9);
    w_to_be(tb, 32, hw);
    let nw = zts_tw(6);
    w_set64(nw, prev_num);
    w_to_be(tb, 64, nw);
    let d = zc_b + 128;
    w_to_be(d, 0, srw);
    let a = zts_tw(0);
    zts_addr(a);
    return zs_emit(a, 3, tb, d, 32);
}

// (ts1 * 1000 + ms1) < (ts2 * 1000 + ms2) over 128-bit arithmetic.
fn zts_millis_lt(ts1: u64, ms1: u64, ts2: u64, ms2: u64) -> u64 {
    let a = zts_tw(1);
    let b = zts_tw(2);
    let k = zts_tw(3);
    w_set64(a, ts1);
    w_set64(k, 1000);
    w_mul(a, a, k);
    w_set64(k, ms1);
    w_add(a, a, k);
    w_set64(b, ts2);
    w_set64(k, 1000);
    w_mul(b, b, k);
    w_set64(k, ms2);
    w_add(b, b, k);
    return w_lt(a, b);
}

// apply_checkpoints (finalizeTempo): static -> StaticCallNotAllowed revert,
// sender must be the ZoneInbox.
fn zts_apply(tab: u64, nh: u64, sender: u64) -> u64 {
    if zc_static {
        return zq_sel(0xbeaba5b7);
    }
    if zc_addr_eq3(sender, 0x1c000000, 0, 1) == 0 {
        return zts_err(0x19806398);
    }
    return zts_finalize(tab, nh);
}

var zts_tab: u64;    // pair table for decoded headers (1024 pairs)

// TempoState::call_with_l1_state.
fn zts_call(inp: u64, n: u64, caller: u64) -> u64 {
    let ri = zc_charge_input(n);
    if ri != 0 {
        return ri;
    }
    if n < 4 {
        return zc_missing_selector();
    }
    let sel = zc_sel(inp);
    za_begin(inp, n);
    if sel == 0x80a4cbc8 {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let h = zts_tw(4);
        let r = zts_hash(h);
        if r != 0 {
            return r;
        }
        zo_reset();
        return zo_word(h);
    }
    if sel == 0x1d04645f {
        if za_static_len_ok(0) == 0 {
            return zq_rev_empty();
        }
        let nv = zts_tw(3);
        let r2 = zts_number(nv);
        if r2 != 0 {
            return r2;
        }
        zo_reset();
        return zo_u64(load64(nv));
    }
    if sel == 0xfe770099 {
        if gas_tempo >= TEMPO_T13 {
            return zc_unknown_selector(inp);
        }
        if za_check(ZA_BYTES, 1) != 0 {
            return zq_rev_empty();
        }
        let o = za_u64_at(0);
        store64(zts_tab, za_p + o + 32);
        store64(zts_tab + 8, za_u64_at(o));
        let r3 = zts_apply(zts_tab, 1, caller);
        if r3 == 0 {
            zo_reset();
        }
        return r3;
    }
    if sel == 0x3552b2d1 {
        if gas_tempo < TEMPO_T13 {
            return zc_unknown_selector(inp);
        }
        let cnt = za_bytes_array(0, 1, zts_tab, 1024);
        if cnt == ZC_MAX {
            return zq_rev_empty();
        }
        let r4 = zts_apply(zts_tab, cnt, caller);
        if r4 == 0 {
            zo_reset();
        }
        return r4;
    }
    return zc_unknown_selector(inp);
}

// TempoState::initialize(header_rlp) (genesis): not reached by the SPF.

@legacy;
