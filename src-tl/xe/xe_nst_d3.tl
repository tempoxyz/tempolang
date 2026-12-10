// xe_nst_d3.tl: xe_nst.tl's node-state accessors over disk3 (node/state_disk3.tl,
// the record table store/v3_rt.tl), linked in its place by STATE_FILES=xe
// XE_COLD=disk3 (docs/engine/state_iface.md section 7, phase 1). The same
// names and contracts; two differences:
//
//   handles  disk3 keeps no record handles (state_hint_find answers 0 and
//            state_sstore leaves if_rec 0): a successful write returns
//            XN_NOREC, never the refusal 0, and XN_NOREC is never offered
//            back as a hint. A read's handle (xn_rdh's xn_lrec) is the
//            record table's handle of the entry it found (store/v3_rt.tl
//            v3t_hs, which bk_state_sload leaves in if_shint), and a write
//            offered one hands it to disk3's write (state_disk3.tl
//            d3_slot_hinted: taken only while it names a live entry of the
//            same key, else the entry is looked up as before), so
//            x3_put_nonce's writes of the ring slots and seen entries
//            x3_ring_need read skip the second record-table lookup.
//   journal  xn_jn / xn_jmark / xn_jent read the record table's journal of
//            the open block (v3t_jpush: one record per write in write order,
//            truncated by a revert), not store/state.tl's: an account write
//            or destroy is kind 1, a slot write kind 2 (its owner's address
//            and the raw slot key from the entries). Repeats are listed (one
//            record per write: a key's first write pushes two, its
//            version made and changed); a destroy is its account's kind 1,
//            like a balance or nonce write, its slots not one by one, which
//            TL_XE=3's x3_inv takes as the account's facts read again
//            (xn_jacct; it caches no storage of a holder account, and no
//            chain destroys a TIP-20, the registry or the fee manager).
//            xn_jval and xn_jacct read the entry's key as it is now (no
//            record in place, unlike store/state.tl's).
//   marks    a revert truncates the journal: a mark taken before a
//            checkpoint the open block later reverts to can lie past
//            xn_jn(), and writes after that revert then sit below the mark.
//            So a consumer takes its mark after every checkpoint it can be
//            reverted past (x3 marks after the hot segment, inside the
//            block; the general segment's reverts go no lower) and reads
//            mark >= xn_jn() as nothing new, never indexing from the mark.
//   owner    L only: the journal is the record table's owner's; a forked
//            process holds a stale copy, so the three halt there (93).
//
// Checked.

@deterministic;

// A successful write on a backend that keeps no record handles.
const XN_NOREC = 18446744073709551615;

// TL_X3_HKR=1: x3 hashes the trie keys of the slots its ring fill reads
// (xe_x3.tl x3_hk_r1, in its keccak256_many batches) and hints each at its
// read (xn_hk_hint: store/mpt.tl st_hk_hint), so disk3's answer of a
// record-table miss (state_disk3_hot.tl d3h_answer1) takes it instead of
// hashing the key again; TL_D3H_CHECK=1 recomputes every one it takes.
// On by default since its 75 GiB A/B (docs/REAL_STATE.md, 2026-12-02:
// 100,026 against 94,572 tx/s); TL_X3_HKR=0 turns it off.
var xn_hk_k: [u8; 16] = "TL_X3_HKR=";
enum XnHk {
    Unread,
    Off,
    On,
}
var xn_hkv: XnHk;
fn xn_hk_on() -> u64 {
    if xn_hkv == XnHk.Unread {
        xn_hkv = XnHk.Off;
        if imp_env(bufaddr(xn_hk_k), 10, 1) == 1 {
            xn_hkv = XnHk.On;
        }
    }
    if xn_hkv == XnHk.On {
        return 1;
    }
    return 0;
}
@total @span(k32, 32, t32, 32) fn xn_hk_hint(k32: u64, t32: u64) -> u64 {
    return st_hk_hint(k32, t32);
}
// TL_D3H_SPRE=1: x3 tells disk3's nonce tables that the seen read it is
// about to make is seen[h]'s (its round 2 hashed the slot in a batch), so
// the answer after a ring answer needs no keccak (state_disk3_hot.tl
// d3h_sp_hint, d3h_sp_take). On by default since its 75 GiB box A/B (Rust-replayed 6/6);
// TL_D3H_SPRE=0 turns it off.
@total fn xn_sp_on() -> u64 {
    if d3h_spre == 1 {
        return 1;
    }
    return 0;
}
@span(k32, 32, h32, 32) fn xn_sp_hint(k32: u64, h32: u64) -> u64 {
    return d3h_sp_hint(k32, h32);
}
// seen slots matched by a hint, and waiting ones hashed at a later read
@total fn xn_sp_taken() -> u64 {
    return d3h_n_spt;
}
@total fn xn_sp_late() -> u64 {
    return d3h_n_spl;
}

// the hints the state took (a record-table miss it answered without a keccak)
@total fn xn_hk_taken() -> u64 {
    return st_hk_nt;
}

// 1: x3 hashes the trie keys of the new seen and empty ring slots ahead
// in its keccak256_many batches (x3_keys) and passes them directly to
// disk3's bk_state_sstore_zh so v3t_sfill_h caches hs in the record table
// and r3 streaming hashes nothing on L.
@total fn xn_tkeys_on() -> u64 {
    return 1;
}

@span(a20, 20, k32, 32, t32, 32, v32, 32) fn xn_wr_h(a20: u64, k32: u64, t32: u64, v32: u64) -> u64 {
    // phase 2: the write front, as xn_wr's (one writer per key: xe's
    // write set, never the record table)
    if xn_wfront_on() == 1 && d3_xe_nm_own(a20) == 0 {
        return xn_wr_p2(a20, k32, v32);
    }
    if bk_state_sstore_zh(a20, k32, v32, t32, 0) != IfRes.Ok {
        return 0;
    }
    if if_rec == 0 {
        return XN_NOREC;
    }
    return if_rec;
}

// xn_wr_h when the caller already proved the slot's parent-state value is
// zero (x3_put_nonce on a fresh seen entry or an empty ring slot).
@span(a20, 20, k32, 32, t32, 32, v32, 32) fn xn_wr_hz(a20: u64, k32: u64, t32: u64, v32: u64) -> u64 {
    // phase 2: the write front, as xn_wr's (one writer per key: xe's
    // write set, never the record table)
    if xn_wfront_on() == 1 && d3_xe_nm_own(a20) == 0 {
        return xn_wr_p2(a20, k32, v32);
    }
    if bk_state_sstore_zh(a20, k32, v32, t32, 1) != IfRes.Ok {
        return 0;
    }
    if if_rec == 0 {
        return XN_NOREC;
    }
    return if_rec;
}

// x3_put_nonce's slot hashes (xe_nst.tl's): none over disk3, whose
// record table hashes its own keys: xn_sha 0, so x3 keeps no hash, and
// xn_wr_hv is xn_wr_h or xn_wr_hz.
@total @span(a20, 20) fn xn_sha(a20: u64) -> u64 {
    return 0;
}

@total @span(k32, 32) fn xn_shv(a: u64, k32: u64) -> u64 {
    return 0;
}

@total fn xn_spfh(hv: u64, stage: u64, ov: u64) -> u64 {
    return 0;
}

@span(a20, 20, k32, 32, t32, 32, v32, 32) fn xn_wr_hv(a20: u64, k32: u64, t32: u64, v32: u64, z: u64, ha: u64, hv: u64) -> u64 {
    if z == 1 {
        return xn_wr_hz(a20, k32, t32, v32);
    }
    return xn_wr_h(a20, k32, t32, v32);
}

// Cache prefetches (xe_nst.tl's): none over disk3, whose reads go
// through its own prefetch seam (xn_pf).
@total @span(a20, 20, k32, 32) fn xn_spf(a20: u64, k32: u64, stage: u64) -> u64 {
    return 0;
}

@total @span(a20, 20, k32, 32) fn xn_spfb(a20: u64, k32: u64, stage: u64) -> u64 {
    return 0;
}

// xe_nst.tl's xn_seen_note: noted as the handler notes a seen slot it
// derives (node/handler.tl hd_seen_note), so disk3's record-table miss of
// it is answered from the nonce ring's tables (node/state_disk3_hot.tl
// d3h_noted: a seen slot the tables do not name is zero) instead of a
// store read on L.
@span(k32, 32) fn xn_seen_note(k32: u64) -> u64 {
    return hd_seen_note(k32);
}

// The XP line's store reads on L (xe/xe_glue.tl), since the last line:
//   l_sa= l_ss=   account and slot fills of the record table that read
//                 the store on L (no nonce-ring, side-table or prefetch
//                 answer: node/state_disk3.tl d3_stat 10, 11)
//   l_sus=        the µs those reads took (d3_stat 12)
//   sealw_us=     the µs L waited for disk3's stager ring inside seals
//                 (node/state_disk3_stx.tl d3x_room's waits in d3s_keep's
//                 build; TL_D3X_SEALNB=1 keeps it 0)
//   bpcap=        this block's selection cap from the stager ring's fill
//                 (xn_selcap, TL_D3X_SEALNB=1), - when none
//   put_b=        the bytes L put in the stager's ring since the last line
//                 (entries built: this block's at its seal, commits' from
//                 staging)
//   ring_mib=     the ring's entries not taken, MiB, after the seal
//   tk_n= tk_us=  entries the stager took since the last line, and their
//                 mean us finalizing (its take time per entry)
//   bpb_mib=      TL_D3X_SEALNB's occupancy budget a block, MiB (0 off)
//   bp0=          selections its cap made empty so far
// The prefetch-then-execute stage's measure: every one is a device or page
// read L waited for.
var xn_lr_a: u64;
var xn_lr_s: u64;
var xn_lr_ns: u64;
// " l_s" and the key's last letter, then "=" and the count
fn xn_lr_kv(c: u64, v: u64) -> u64 {
    put(' ');
    put('l');
    put('_');
    put('s');
    put(c);
    put('=');
    put_num(v);
    return 0;
}

var xn_lr_sw: u64;
var xn_k_sw: [u8; 16] = " sealw_us=";
var xn_k_bp: [u8; 16] = " bpcap=";
var xn_k_pb: [u8; 16] = " put_b=";
var xn_k_rm: [u8; 16] = " ring_mib=";
var xn_k_tn: [u8; 16] = " tk_n=";
var xn_k_tu: [u8; 16] = " tk_us=";
var xn_k_bb: [u8; 16] = " bpb_mib=";
var xn_k_b0: [u8; 16] = " bp0=";
var xn_lr_pb: u64;
var xn_lr_tn: u64;
var xn_lr_tns: u64;
fn xn_lreads() -> u64 {
    let sw = d3x_sealw_ns();
    d3_say(bufaddr(xn_k_sw), 16);
    put_num(wsub(sw, xn_lr_sw) / 1000);
    xn_lr_sw = sw;
    d3_say(bufaddr(xn_k_bp), 16);
    let bp = d3x_bp_cap1();
    if bp == 0 {
        put('-');
    } else {
        put_num(bp - 1);
    }
    let sb = d3x_xp(0);
    d3_say(bufaddr(xn_k_pb), 16);
    put_num(wsub(sb, xn_lr_pb));
    xn_lr_pb = sb;
    d3_say(bufaddr(xn_k_rm), 16);
    put_num(d3x_xp(1) / 1048576);
    let tn = d3x_xp(2);
    let tns = d3x_xp(3);
    let dn = wsub(tn, xn_lr_tn);
    d3_say(bufaddr(xn_k_tn), 16);
    put_num(dn);
    d3_say(bufaddr(xn_k_tu), 16);
    if dn > 0 {
        put_num(wsub(tns, xn_lr_tns) / dn / 1000);
    } else {
        put('0');
    }
    xn_lr_tn = tn;
    xn_lr_tns = tns;
    d3_say(bufaddr(xn_k_bb), 16);
    put_num(d3x_xp(4) / 1048576);
    d3_say(bufaddr(xn_k_b0), 16);
    put_num(d3x_xp(5));
    let a = d3_stat(10);
    let s = d3_stat(11);
    let ns = d3_stat(12);
    xn_lr_kv('a', wsub(a, xn_lr_a));
    xn_lr_kv('s', wsub(s, xn_lr_s));
    put(' ');
    put('l');
    put('_');
    put('s');
    put('u');
    put('s');
    put('=');
    put_num(wsub(ns, xn_lr_ns) / 1000);
    xn_lr_a = a;
    xn_lr_s = s;
    xn_lr_ns = ns;
    return 0;
}

// xe_pipe.tl xe_sel_take's cap from the cold tier: disk3's stager ring's
// fill with TL_D3X_SEALNB=1 (node/state_disk3_stx.tl d3x_selcap), nlast
// the last block's transactions; 18446744073709551615 (none) otherwise.
fn xn_selcap(nlast: u64) -> u64 {
    return d3x_selcap(nlast);
}

// xe_nst.tl's xn_gnm. A disk3 node starts from a datadir at any height,
// so its genesis lines are not the origin of the state it runs on; instead
// the nonce tables' builder checks (P) at the finalized view it read
// (node/state_disk3_hot.tl d3h_tokchk: every live slot of the precompile a
// ring slot, the seen slot of a hash the ring holds, or the pointer). Every
// state x3 meets descends from that view, so (P) holds for each: 1 once the
// owner holds the token, else 0 (not checked yet, or not clean).
fn xn_gnm() -> u64 {
    if d3n_on() == 1 {
        // the Nonce precompile's own database: its open's check
        return d3n_tokh();
    }
    if d3h_st == D3hSt.Reading && d3h_me() == 1 {
        d3h_poll(0);
    }
    if d3h_tokh() == 1 && d3h_me() == 1 {
        return 1;
    }
    return 0;
}

// xe_nst.tl's genesis ring expiry: 0, never checked (as xn_gnm), so no
// expired-genesis token (xe_x3.tl x3_gexp).
var xn_gxz: [u8; 96];
@total fn xn_gx() -> u64 {
    return 0;
}

@total fn xn_gxt() -> u64 {
    return 0;
}

@total fn xn_gxp() -> u64 {
    return 0;
}

@span(return, 96) fn xn_gxv() -> u64 {
    return bufaddr(xn_gxz);
}

// 1 when a20 is the expiring-nonce precompile and its ring and seen tables
// answer the record table's misses (node/state_disk3_hot.tl, held: d3h_st
// 1): its ring slots and seen entries are read from memory there, so a
// prefetch would only read their pages from the device.
// The tables are built by a forked builder (d3h_st 3) and adopted only by
// a poll on their owner: disk3's own miss path polls (d3h_answer1), but
// over disk3 x3 prefetches the precompile's keys while the tables are not
// held, so no miss reaches that path and, with xe's intake (TL_XE_SRC=1:
// no split mempool process), nothing else polls them. Polled here (once
// the builder has finished, not waiting).
@span(a20, 20) fn xn_d3h_holds(a20: u64) -> u64 {
    if d3n_is(a20) == 1 {
        // resident in the Nonce precompile's own database (TL_D3_NDB)
        return 1;
    }
    if d3h_st == D3hSt.Reading && d3h_me() == 1 {
        d3h_poll(0);
    }
    if d3h_st != D3hSt.Held {
        return 0;
    }
    return mem_eq(a20, bufaddr(d3h_naddr), 20);
}

// The ring's dump for x3's arenas (xe/xe_x3r.tl), served by disk3's
// feeder off L (node/state_disk3_hot.tl d3hd_*): request n tuples from ring
// index i0 on (1 asked, 0 not: tables not adopted, a request still out);
// the answer (0 not yet, 1 still, 2 ask again), with info's words the
// tuples written and P, the committed ring pointer they hold; tuple j
// (i + 1 | h | seen[h], 96 bytes). Never waits.
// Phase 2's general-tier fills on the XP line (xe_gw_d3.tl xg_fill_print).
fn xn_p2_print() -> u64 {
    d3_xe_p2_tprint();
    return xg_fill_print();
}

@total fn xn_ring_dump_has() -> u64 {
    return 1;
}

fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {
    if d3n_on() == 1 {
        // served by the NDB root engine's relay (store/ndb_r3.tl)
        return ndr_dump_req(i0, n);
    }
    return d3hd_req(i0, n);
}

@span(info, 16) fn xn_ring_dump_get(info: u64) -> u64 {
    if d3n_on() == 1 {
        let r2 = ndr_dump_get();
        if r2 == 1 {
            pf_w64(info, 16, 0, ndr_dump_cnt());
            pf_w64(info, 16, 8, ndr_dump_ptr());
        }
        return r2;
    }
    let r = d3hd_get();
    if r == 1 {
        pf_w64(info, 16, 0, d3hd_cnt());
        pf_w64(info, 16, 8, d3hd_ptr());
    }
    return r;
}

// Tests (TL_X3R_WAIT=1): wait for the dump's answer, up to 60 s. 1 once
// answered, 0 not.
fn xn_ring_dump_wait() -> u64 {
    let n = 0;
    while n < 60000 fuel 60000 {
        if d3n_on() == 1 {
            if ndr_dump_get() != 0 {
                return 1;
            }
        } else if d3hd_get() != 0 {
            return 1;
        }
        v2wd_nap(1000);
        n = n + 1;
    }
    return 0;
}

@span(return, 96) fn xn_ring_dump_at(j: u64) -> u64 {
    if d3n_on() == 1 {
        return ndr_dump_t(j);
    }
    return d3hd_t(j);
}

@total fn xn_hpf(h: u64) -> u64 {
    return 0;
}

// 1 when a record handle the caller guessed may be offered to a read
// (xn_rdh): the state checks it is that slot's record (store/state.tl
// st_hint_slot) and looks the slot up when it is not. Over disk3 handles are not records: never.
@total fn xn_guess_on() -> u64 {
    return 0;
}

@total fn xn_hpfw(h: u64) -> u64 {
    return 0;
}

// The value of slot k32 of a20 (32 big-endian bytes) into out32; h a
// handle, 0 or XN_NOREC. 1 when the state answered.
@span(a20, 20, k32, 32, out32, 32) fn xn_rd(a20: u64, k32: u64, h: u64, out32: u64) -> u64 {
    if h != 0 && h != XN_NOREC {
        state_hint_set(h);
    }
    if state_sload(a20, k32, out32) != IfRes.Ok {
        return 0;
    }
    return 1;
}

// xn_rdh (xe_nst.tl's): xn_lrec the record table's handle of the entry
// the read found (bk_state_sload's if_shint: 0 with TL_D3_SHINT=0, and
// never taken outside the table's owner, whose readers' handles are not
// the table's).
var xn_lrec: u64;

@span(a20, 20, k32, 32, out32, 32) fn xn_rdh(a20: u64, k32: u64, h: u64, out32: u64) -> u64 {
    xn_lrec = 0;
    if_shint = 0;
    let r = xn_rd(a20, k32, h, out32);
    if r == 1 && v3t_isown() == 1 {
        xn_lrec = if_shint;
    }
    return r;
}

// xe_nst.tl's xn_ring_rd: ring slot i read with its index offered, as
// the handler's fast lane offers it (node/handler_ft.tl hd_ftn_mark), so a
// record-table miss is answered from the nonce ring's tables
// (node/state_disk3_hot.tl d3h_ring_at) whatever block x3's fill is ahead
// of: the tables' own prediction knows only the committed pointer.
@span(a20, 20, k32, 32, out32, 32) fn xn_ring_rd(i: u64, a20: u64, k32: u64, h: u64, out32: u64) -> u64 {
    hd_copy(bufaddr(hd_ringk), k32, 32);
    hd_ringh = wadd(i, 1);
    let r = xn_rdh(a20, k32, h, out32);
    hd_ringh = 0;
    return r;
}

// ---- phase 2's write front (docs/engine/state_iface.md section 7.1) ----
//
// Under TL_XE_D3P2=1 (the knob is the build switch's, node/state_disk3_xe.tl:
// it calls xn_p2_set at start), with the general tier's tip store linked
// (xg_active 1; its stub, xe_gw_d3_none.tl, answers 0), a write on L goes to xe's write set, never to
// disk3's record table: one writer per key. xn_wr then interns the slot's
// kid (xk_intern, pending until the close seals it), reads the key's value
// before the write from xe's tip (xe_gw_d3.tl xg_sload), sets the tip
// (xg_tip_set), and puts one entry in
// program order into the block's open range, which the block driver
// parked at the block's open (xw_begin, xw_park) and unparks at its close
// (xw_unpark, xn_wf_close, xw_end). xw_coalesce keeps the last entry of a
// key with its first entry's old value. A write with no open range, a key
// table that is full or a ring that is full is refused (0), so a write
// never skips the write set.
enum XnP2 {
    Off,
    On,
}
var xn_p2: XnP2;
const XN_WF_SITE = 1501;           // xs_own's site
var xn_wf_n: u64;                  // entries put
var xn_wf_old: [u8; 32];
fn xn_p2_set(on: u64) -> u64 {
    xn_p2 = XnP2.Off;
    if on == 1 {
        xn_p2 = XnP2.On;
        xn_jcan = d3s_env(bufaddr(xn_k_jcan), 11, d3_env_read(), 0);
    }
    return 0;
}
fn xn_wfront_on() -> u64 {
    if xn_p2 == XnP2.On && xg_active() == 1 {
        return 1;
    }
    return 0;
}
@span(a20, 20, k32, 32, v32, 32) fn xn_wr_p2(a20: u64, k32: u64, v32: u64) -> u64 {
    // never the Nonce precompile under the channel (xn_wr routes it to L's
    // table): one reaching here halts (95)
    d3_xe_nm_wguard(a20, 1);
    let o = xs_own(XN_WF_SITE);
    let kid = xk_intern(o, a20, k32, XsKind.Slot);
    if kid == 0 {
        return 0;
    }
    // the key's value before this write: xe's tip (the hot segment's or the
    // general tier's last write in this block, else the committed value
    // xc_fill handed over), never the record table, stale for an xe-owned key
    let old = bufaddr(xn_wf_old);
    if xg_sload(o, a20, k32, old) != IfRes.Ok {
        return 0;
    }
    xg_tip_set(kid, XsKind.Slot, v32);
    let b = xw_unpark(o);
    if b == 0 {
        return 0;
    }
    let r = xw_put(b, kid, XsKind.Slot, v32, old);
    if xw_park(b) != 0 || r != 0 {
        return 0;
    }
    xn_wf_n = wadd(xn_wf_n, 1);
    // TL_XE_P2S: a full batch into r3 now (node/state_disk3_xe.tl)
    d3_xe_p2_stream(o);
    return XN_NOREC;
}
// 1 when the general tier refused the open block (xe_gw_d3.tl xg_refuse):
// the block's root and seal refuse it (node/state_disk3_xe.tl).
fn xn_wf_refused() -> u64 {
    if xn_wfront_on() == 0 {
        return 0;
    }
    return xg_refused();
}
// The block driver's close, before xw_unpark and xw_end: the block's kids
// sealed (their hashed keys made, one keccak256_many batch at a time),
// so everything downstream reads hashed keys from the key table.
fn xn_wf_close() -> u64 {
    if xn_wfront_on() == 0 {
        return 0;
    }
    // the general tier's entries (xe_gw_d3.tl xg_emit), after the hot
    // segment's, into the parked range
    let o = xs_own(XN_WF_SITE);
    let b = xw_unpark(o);
    if b != 0 {
        xg_emit(o, b);
        xw_park(b);
    }
    return xk_hseal(o);
}

// Slot k32 of a20 takes v32; h a handle or 0. The record written (a handle
// for the next time), or 0 when the state refused.
@span(a20, 20, k32, 32, v32, 32) fn xn_wr(a20: u64, k32: u64, h: u64, v32: u64) -> u64 {
    // phase 2's Nonce precompile channel (node/state_disk3_xe.tl
    // TL_XE_D3P2_NM): its slots the record table's, the rest the write front's
    if xn_wfront_on() == 1 && d3_xe_nm_own(a20) == 0 {
        return xn_wr_p2(a20, k32, v32);
    }
    if h != 0 && h != XN_NOREC {
        if_shint = h;              // xn_rdh's handle: d3_slot_hinted checks it
    }
    if state_sstore(a20, k32, v32) != IfRes.Ok {
        return 0;
    }
    if if_rec == 0 {
        return XN_NOREC;
    }
    return if_rec;
}

// x3_put_nonce's write of ring slot i (k32 its raw slot), with the index
// offered as xn_ring_rd offers it: a record-table miss (a slot x3's fill did
// not read, as with TL_X3_COV=1, which holds the ring without reading it) is
// answered from the nonce ring's tables (state_disk3_hot.tl d3h_ring_at)
// instead of a store read L waits for.
@span(a20, 20, k32, 32, v32, 32) fn xn_ring_wr(i: u64, a20: u64, k32: u64, h: u64, v32: u64) -> u64 {
    hd_copy(bufaddr(hd_ringk), k32, 32);
    hd_ringh = wadd(i, 1);
    let r = xn_wr(a20, k32, h, v32);
    hd_ringh = 0;
    return r;
}

// Prefetch (xe_nst.tl's contract: xn_pf queues a slot, xn_pf_acct an
// account record, xn_pf_flush issues the queue, xn_pf_on 1 when the
// backend batches). Over disk3 the queue is the admission prefetch's key
// list (node/state_disk3_pf.tl v3k_add, deduped), and a flush is one
// d3_prefetch: the keys the record table lacks read in one io_uring batch
// and filled as committed entries (an account record holds its existence,
// nonce, code hash and configuration commitment), so the reads that follow
// find them resident. On only where disk3's prefetch is set up (TL_V3_PF
// not 0 or 3: its buffers and ring exist) and in the table's owner; else
// every call is a no-op and the reads go to the store one by one. Hints
// only: a key not prefetched is read as before.
var xn_pfq: u64;                   // keys queued since the last flush
var xn_pfz: [u8; 32];
// Under phase 2 (xn_wfront_on): the queued keys' kids, u32 each, filled into
// the general tier's tip at the flush in one batch (xe_gw_d3.tl
// xg_fill_many), so the first touches that follow find their cells filled
// instead of reading the store one key at a time.
var xn_pfk: [u8; 64512];           // 4 * D3PF_FLUSH
const XN_PFKB = 64512;

// A queued key's kid (the key interned, pending until the close seals it):
// 0 when the key table refuses it (the key then fills on first touch).
@span(a20, 20, k32, 32) fn xn_pf_p2(a20: u64, k32: u64, kind: XsKind) -> u64 {
    let kid = xk_intern(xs_own(XN_WF_SITE), a20, k32, kind);
    if kid == 0 || xn_pfq >= D3PF_FLUSH {
        return 0;
    }
    store32(mpt_sl(bufaddr(xn_pfk), XN_PFKB, wmul(xn_pfq, 4), 4), kid);
    return xn_pf_more();
}

fn xn_pf_on() -> u64 {
    if d3pf_on == 0 || d3pf_on == 3 || v3t_isown() != 1 {
        return 0;
    }
    return 1;
}

@span(a20, 20, k32, 32) fn xn_pf(a20: u64, k32: u64) -> u64 {
    if xn_pf_on() == 0 || xn_d3h_holds(a20) == 1 {
        return 0;
    }
    if xn_wfront_on() == 1 {
        if d3_xe_nm_own(a20) == 1 {
            return 0;
        }
        return xn_pf_p2(a20, k32, XsKind.Slot);
    }
    xn_pf_start();
    v3k_add(2, a20, k32);
    return xn_pf_more();
}

@span(a20, 20) fn xn_pf_acct(a20: u64) -> u64 {
    if xn_pf_on() == 0 {
        return 0;
    }
    if xn_wfront_on() == 1 {
        return xn_pf_p2(a20, bufaddr(xn_pfz), XsKind.ABal);
    }
    xn_pf_start();
    v3k_add(1, a20, bufaddr(xn_pfz));
    return xn_pf_more();
}

fn xn_pf_flush() -> u64 {
    if xn_pfq == 0 || xn_pf_on() == 0 {
        xn_pfq = 0;
        return 0;
    }
    if xn_wfront_on() == 1 {
        // the batch's keys read once (d3_fill_ahead's own prefetch) and their
        // tier cells filled
        let n = xn_pfq;
        xn_pfq = 0;
        if n > D3PF_FLUSH {
            n = D3PF_FLUSH;
        }
        let kn = wmul(n, 4);
        xg_fill_many(xs_own(XN_WF_SITE), mpt_sl(bufaddr(xn_pfk), XN_PFKB, 0, kn), kn);
        return 0;
    }
    d3_prefetch();
    v3k_reset();
    xn_pfq = 0;
    return 0;
}

// A queue's first key starts the list afresh (admission's block batch may
// have left one).
fn xn_pf_start() -> u64 {
    if xn_pfq == 0 {
        v3k_reset();
    }
    return 0;
}

// One more key; a list near full is issued now (the batch reads at most
// D3PF_FLUSH keys, as d3_fill_ahead's).
fn xn_pf_more() -> u64 {
    xn_pfq = wadd(xn_pfq, 1);
    if xn_pfq >= D3PF_FLUSH {
        return xn_pf_flush();
    }
    return 0;
}

// ---- x3's journal under phase 2 -------------------------------------------------
// Under phase 2 the general segment's writes go to the general tier's tip
// (xe_gw_d3.tl), never to disk3's record table, so the record table's
// journal holds none of them and x3_inv / x3_after1 would keep stale cells.
// xn_jn / xn_jmark / xn_jent then read the tier's own journal (one entry
// per write, in write order, truncated by xg_revert): each entry's kid
// through the key table (xe_st.tl xk_kind, xk_addr, xk_slot). xn_jval and
// xn_jacct read through bk_state, which phase 2 routes to the tier, so they
// answer the tip. With phase 2 off nothing here runs.
// TL_XN_JCAN=1 (canary): the tier's journal reads as empty, the gap this
// closes, so x3 keeps stale cells; a check that catches it must fail.
var xn_k_jcan: [u8; 16] = "TL_XN_JCAN=";
// 1 when the knob is set: read once, when phase 2 switches on (xn_p2_set)
var xn_jcan: u64;
fn xn_p2_jn() -> u64 {
    if xn_jcan == 1 {
        return 0;
    }
    return xg_jlen();
}
// Entry i: 1 an account key (its address into a20), 2 a slot (its
// owner's address into a20, the raw slot key into k32), 0 past it.
@span(a20, 20, k32, 32) fn xn_p2_jent(i: u64, a20: u64, k32: u64) -> u64 {
    let kid = xg_jkid(i);
    if kid == 0 {
        return 0;
    }
    hd_copy(a20, xk_addr(kid), 20);
    if xk_kind(kid) == XsKind.Slot {
        hd_copy(k32, xk_slot(kid), 32);
        return 2;
    }
    return 1;
}

// The open block's journal (store/v3_rt.tl: one record per write, in
// write order, truncated by a revert): its length.
fn xn_jn() -> u64 {
    xn_d3_own();
    if xn_wfront_on() == 1 {
        return xn_p2_jn();
    }
    // state.tl's journal holds at most ST_J_CAP (4,194,304) records and its
    // consumers' walks are sized to it; disk3's open block may journal up
    // to V3T_JMAX (8,388,608): halt rather than hand them a longer one
    let n = v3t_jn;
    if n > 4194304 {
        exit(95);
        return 0;
    }
    return n;
}

// The journal is the owner's (L's): a forked process halts (93).
fn xn_d3_own() -> u64 {
    if v3t_isown() != 1 {
        exit(93);
    }
    return 0;
}

// A mark: every write after it is listed from the returned length on
// (disk3 journals every write, so no new epoch is needed).
fn xn_jmark() -> u64 {
    xn_d3_own();
    if xn_wfront_on() == 1 {
        // every general-tier write is journaled (xe_gw_d3.tl xg_prewrite):
        // the length is the mark, with no checkpoint on the tier's stack
        return xg_jlen();
    }
    return v3t_checkpoint();
}

// Journal entry i: 1 for an account written or destroyed (its address into
// a20), 2 for a slot written (its owner's address into a20, the raw slot key
// into k32), 0 past the journal.
@span(a20, 20, k32, 32) fn xn_jent(i: u64, a20: u64, k32: u64) -> u64 {
    xn_d3_own();
    if xn_wfront_on() == 1 {
        return xn_p2_jent(i, a20, k32);
    }
    if i >= v3t_jn {
        return 0;
    }
    let j = v3t_j(i);
    let kind = v3t_r(j, V3T_JE, 0);
    let v = v3t_r(j, V3T_JE, 8);
    if kind == 1 || kind == 3 {
        let e = v3t_r(v3t_av(v), V3T_AV, 8);
        hd_copy(a20, mpt_sl(v3t_a(e), V3T_AE, 24, 20), 20);
        return 1;
    }
    if kind == 2 || kind == 4 {
        let s = v3t_r(v3t_sv(v), V3T_SV, 8);
        hd_copy(k32, v3t_sslot32(s), 32);
        hd_copy(a20, mpt_sl(v3t_a(v3t_sacct(s)), V3T_AE, 24, 20), 20);
        return 2;
    }
    return 0;
}

// Journal entry i's slot: its value now into out32 (1), else 0. disk3
// keeps no record to read in place: a read of the owner's slot.
var xn_d3_a: [u8; 32];
var xn_d3_k: [u8; 32];
var xn_d3_b: [u8; 64];
@span(out32, 32) fn xn_jval(i: u64, out32: u64) -> u64 {
    if xn_jent(i, bufaddr(xn_d3_a), bufaddr(xn_d3_k)) != 2 {
        return 0;
    }
    return xn_rd(bufaddr(xn_d3_a), bufaddr(xn_d3_k), 0, out32);
}

// Journal entry i's account as it is now (xe_nst.tl's xn_jacct): bit 0 it
// exists, 1 it has code, 2 its nonce is 0, 3 a configuration commitment; a
// destroyed or missing account reads as nonce 0 and no code. XE_U64 for
// another entry or when the state did not answer.
fn xn_jacct(i: u64) -> u64 {
    let a = bufaddr(xn_d3_a);
    if xn_jent(i, a, bufaddr(xn_d3_k)) != 1 {
        return 18446744073709551615;
    }
    if xn_exists(a) == 0 {
        return 4;
    }
    let cd = xn_acct(a, bufaddr(xn_d3_b));
    if cd == 18446744073709551615 {
        return cd;
    }
    let v = 1;
    if (cd & 1) != 0 {
        v = v | 2;
    }
    if (cd >> 1) == 0 {
        v = v | 4;
    }
    if xn_cc(a, bufaddr(xn_d3_k)) == 0 {
        return 18446744073709551615;
    }
    let k = bufaddr(xn_d3_k);
    if (load64(k) | load64(k + 8) | load64(k + 16) | load64(k + 24)) != 0 {
        v = v | 8;
    }
    return v;
}

// r3's counter k (xe_nst.tl's): disk3's roots are its pipeline's, not
// timed here.
@total fn xn_r3_us(k: u64) -> u64 {
    return 0;
}

// (xe_nst.tl's) disk3's writes reach its r3 as they are made.
@total fn xn_root_early() -> u64 {
    return 0;
}

// The block's close on L (xe_x3.tl x3_after, xe_x3v.tl x3v_keep's end): once
// per executed or verified block, after its writes and before the seal (ok
// 0: refused or failed, its close ends in xc_undo). Phase 2
// (docs/engine/state_iface.md 7.1) ends the block's write-set range here
// and the emit hangs off it; until the seam is attached it only counts.
var xn_bc_n: u64;                  // closes of executed blocks
var xn_bc_rej: u64;                // closes of refused or failed blocks
var xn_bc_num: BlockNum;           // the last close's block
fn xn_block_close(num: BlockNum, ok: u64) -> u64 {
    if ok == 1 {
        xn_bc_n = wadd(xn_bc_n, 1);
    } else {
        xn_bc_rej = wadd(xn_bc_rej, 1);
    }
    xn_bc_num = num;
    // phase 2: a refused or failed block is undone, never registered
    if ok != 1 {
        d3_xe_p2_reject();
    }
    // the EIP-2935 history key two blocks on read ahead off L (TL_D3E_FVH=1)
    d3_xe_hist(num);
    return 0;
}

// Phase 2 (TL_XE_D3P2=1, node/state_disk3_xe.tl d3_xe_p2_start): xe's
// regions mapped and owned before the store opens (xe/xe_in.tl xin_premap).
// 1 when they are.
fn xn_p2_regions() -> u64 {
    return xin_premap();
}
