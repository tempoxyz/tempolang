// mc_d3sf: the build worker's write-set chunks and the validator's feed
// (TL_D3_PWCH=1 with TL_D3SF=1; D3sFeed, docs/engine/disk3_states.md
// machine 38) under the model checker (src-tl/tests/mc.tl), the real
// functions at their own lines (tests/conc/d3sf.files): W's side of
// node/state_disk3_fx.tl (d3b_chunk, d3b_wset, d3b_mix, d3b_cx_void), L's
// glue there (ovl_pw_feed, d3b_sf_void) and the feed in
// node/state_disk3_r3.tl (d3sf_feed_d, d3sf_feed, d3sf_begin, d3sf_arm,
// d3sf_ok, d3sf_fwd, d3sf_rsz, d3sf_mix, d3sf_send, d3sf_undo,
// d3sf_resend, d3sf_void, d3sf_load, d3sf_replayed). One job, generation
// 1, its header words as d3b_post leaves them (D3B_WEND, WN, WH and WCN 0,
// D3B_WGEN 1), r3 at its base (slot 1, P's), two participants:
//
//   p0  L: ovl_pw_feed K times, a yield after each (the voter's hooks
//       between its own steps), then until W's done word ovl_pw_feed and a
//       futex wait on that word (ovl_pw_wait's slices), then the take
//       (d3b_take1): its last ovl_pw_feed, then, unless the job failed
//       (D3B_ST 3), the load on a block opened on the base: d3sf_load while
//       the chunks are not void (it adopts what was fed, or ends the feed
//       and loads plainly), else ovl_load. S 1: r3's position moves off
//       the base after L's second feed (d3s_top and the node's d3_top to
//       another slot); S 2: r3 closes there (d3s_bn); neither ends the feed
//       itself, so d3sf_feed's own check (d3sf_ok) and the take's must.
//   p1  W: 3 chunks: d3b_chunk twice (ovl_pw_tick's: none once they are
//       void), d3b_wset at the job's end (the last chunk), then D3B_ST and
//       the done word (D3B_DONE, written last as d3b_job does) and its
//       wake. Chunk 1 is a destroy (kind 7) and a slot (6), chunk 2 an
//       account (5), chunk 3 a destroy (7). S 3: the last chunk does not
//       fit (ovl_cx_dump's answer past the room): d3b_cx_void (D3B_WEND to
//       D3B_WVOID) after two chunks were published: d3b_wset fails the job
//       (D3B_ST 3) rather than dump over them; S 4: the first one does not
//       fit (nothing published): d3b_wset dumps the whole write set from
//       the area's start (ovl_dump: destroys, accounts, slots, as d3r's
//       dump orders them). tests/conc/d3sf_m_dump.files: S 3's dump over
//       the published chunks (before the fix), a race.
//
//   mc_d3sf S K PB RUNS TOUT
//
// The write-set area is data (races: L reads a record only after the
// D3B_WEND that covers it, and W must not rewrite a byte below it in the
// job); the header words are synchronization words with one writer each.
// Checks: 1 a live feed's bytes (d3sf_fed) past the D3B_WEND L read after
// it, not a chunk's end, or its hash (d3sf_h) not W's over that prefix; 2
// W's own running hash (d3b_x[7]) not the one its chunks' bytes give; 3
// D3B_WEND moved back; 4 a record sent into r3 while r3 is off the feed's
// base or closed since the feed armed; 5 the take: S 0 the whole write set
// fed, each record once and in order, at W's D3B_WH, and adopted by the
// load (nothing sent again); S 1 nothing adopted; every S: no feed live
// after it, one load (none when the job failed); 6 a feed that ended (an
// undo) sent again other keys than those of the records it fed.
//
// Not modelled (stubs below): r3 itself (r3_acct, r3_slot and r3_delacct
// record what was sent; d3s_push what d3sf_resend sends again), the table
// (d3_acct and d3_slot: the record's address and slot words; d3_find: the
// base is slot 1; the take's block, slot 3, nothing written in it), the
// build's records (ovl_cx_dump and ovl_dump write the plan's records
// through the hooks), ovl_load (the bytes it reads; d3sf_replayed's hash
// while it adopts), d3b_post and d3b_job (the setup leaves the header as
// the post does; W stores D3B_ST and D3B_DONE as the job does).

unit R3Close;                       // store/r3.tl's (the copy's d3sf_bn names it)
enum D3sProd {
    Feed = 10,                      // node/state_disk3_r3.tl's site of d3sf_send
}

const PR_FX_SZ = 8192;              // node/propose.tl's mapping, shrunk
const PR_FX_HDR = 4096;
const PR_FX_RAW = 0;
const D3_CODE_CAP = 16777216;
const D3_NONE = 18446744073709551615;
const V3T_NONE = 18446744073709551615;
const MF_BASE = 1;                  // the slot the job builds on
const MF_AREA = 1024;               // the area's bytes the harness registers
const MF_NR = 4;                    // records of the plan
const MF_NC = 3;                    // chunks
const MF_OPEN = 3;                  // the take's open block (on slot 1)
const D3_OV = 1040;

// the load's answer (node/iface.tl's)
enum IfRes {
    Ok,
    Unavailable,
    Invalid,
    NotPrecompile,
}

var pr_fx: u64;
var d3_head: [u8; 32];
var d3s_up: u64;
var d3s_top: u64;
var d3s_bn: R3Close;
var d3s_ncap: u64;
var d3s_p: [u64; 1040];
var d3s_np: u64;

var mf_s: u64;
var mf_k: u64;
var mf_ntop: u64;                   // the node's position (d3_top)
var mf_open: u64;                   // the open block (V3T_NONE until the take opens one)
var mf_loads: u64;                  // ovl_load calls
var mf_wfail: u64;                  // W: d3b_wset's write set did not fit (the job fails, D3B_WHY 6)
var mf_c: u64;                      // W: the chunk ovl_cx_dump writes next (1..3)
var mf_nrec: u64;                   // W: records in its last
var mf_ce: [u64; 4];                // chunk c's end in the area (mf_ce[0] = 0)
var mf_ch: [u64; 4];                // the running hash at it
var mf_rk: [u64; 4];                // record r's kind, in the area's order
var mf_ro: [u64; 4];                // its offset
var mf_cn: [u64; 4];                // chunk c's first record (mf_cn[c - 1] .. mf_cn[c])
var mf_exp: [u8; 512];              // the plan's bytes (the run root's, for the expected hashes)
var mf_sent: u64;                   // L: records sent into r3
var mf_ssum: u64;                   // their keys, in order
var mf_esum: u64;                   // the keys the plan's records give, in order
var mf_rs: u64;                     // keys d3sf_resend sent again
var mf_rsum: u64;                   // and what they were (d3s_push's entries, in order)
var mf_we: u64;                     // L: the last D3B_WEND it read

// ---- what the kept functions call ----

@trusted("mc harness: node/propose.tl's pr_fxm, the harness's mapping") @span(return, PR_FX_SZ) fn pr_fxm() -> u64 {
    if pr_fx == 0 {
        exit(95);
    }
    return pr_fx;
}

@trusted("mc harness: stub: the knobs are set by the setup") fn d3_env_num(key: u64, kn: u64, dflt: u64, lo: u64) -> u64 { return dflt; }
@trusted("mc harness: stub") fn r3s_now() -> u64 { return 0; }
@trusted("mc harness: stub: the caller's buffer") @span(return, n) fn d3_raw(p: u64, n: u64) -> u64 { return p; }
@trusted("mc harness: stub: the node's position") fn d3_top() -> u64 { return mf_ntop; }
@trusted("mc harness: stub: no block open until the take's") fn v3t_open_slot() -> u64 { return mf_open; }
@trusted("mc harness: stub: the take's block is on slot 1") fn v3t_par(x: u64) -> u64 { return MF_BASE; }
@trusted("mc harness: stub: nothing written in the open block yet") fn v3t_ov_alist(x: u64) -> u64 { return 0; }
@trusted("mc harness: stub") fn v3t_ov_slist(x: u64) -> u64 { return 0; }
@trusted("mc harness: stub: the open slot's keys captured") fn d3s_cap_slot(x: u64) -> u64 { return 0; }
@trusted("mc harness: stub: r3 never restarts here") fn d3s_stat(i: u64) -> u64 { return 0; }
@trusted("mc harness: stub: P is sealed in slot 1") @span(d32, 32) fn d3_find(d32: u64) -> u64 { return MF_BASE; }
@trusted("mc harness: stub") @span(a, an, b, bn) fn v3t_eq32(a: u64, an: u64, ai: u64, b: u64, bn: u64, bi: u64) -> u64 { return 0; }
@trusted("mc harness: stub: only kinds 1, 2 and 4 hash here, and the plan has none") @span(p, n, out, 32) fn st_keccak256(p: u64, n: u64, out: u64) -> u64 { mc_fail(9, 1, 0); return 0; }
@trusted("mc harness: stub: the canary's, off") @span(p, n) fn pf_r8(p: u64, n: u64, i: u64) -> u64 { mc_fail(9, 2, 0); return 0; }
@trusted("mc harness: stub: the canary's, off") @span(p, n) fn pf_w8(p: u64, n: u64, i: u64, v: u64) -> u64 { mc_fail(9, 3, 0); return 0; }
@trusted("mc harness: stub: the producer's site check") fn r3_prod(site: u64) -> u64 { return 1; }
@trusted("mc harness: stub: the capture sent") fn d3s_flush_cap() -> u64 { d3s_ncap = 0; return 0; }
@trusted("mc harness: stub: a key sent again, counted") fn d3s_push(x: u64) -> u64 { mf_rs = wadd(mf_rs, 1); mf_rsum = mc_mix(wadd(mf_rsum, x)); return 0; }
@trusted("mc harness: stub: the table's entry of an account") @span(addr20, 20) fn d3_acct(addr20: u64) -> u64 { return mc_hld(addr20) & 4294967295; }
@trusted("mc harness: stub: the table's entry of a slot") @span(addr20, 20, slot32, 32) fn d3_slot(addr20: u64, slot32: u64) -> u64 { return (mc_hld(addr20) ^ mc_hld(slot32)) & 4294967295; }
@trusted("mc harness: stub: the chunks' end") fn ovl_cx_end() -> u64 { return 0; }
@trusted("mc harness: stub") fn ovl_cx_nrec() -> u64 { return mf_nrec; }

@trusted("mc harness: store/mpt.tl's mpt_sl: base + off, off and k checked against n") @span(base, n, return, k) fn mpt_sl(base: u64, n: u64, off: u64, k: u64) -> u64 {
    if off > n || k > n - off {
        exit(96);
    }
    return base + off;
}

// 32 bytes from s + si to d + di: the source's words through the hooks
// (a record's bytes in the area: race-checked), the copy private.
@trusted("mc harness: store/v3_rt.tl's v3t_cp32 over a record in the area into L's private key buffer") @span(d, dn, s, sn) fn v3t_cp32(d: u64, dn: u64, di: u64, s: u64, sn: u64, si: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 4 {
        store64(d + di + i, mc_hld(s + si + i));
        i = i + 8;
    }
    return 0;
}

// ---- r3's side: what was sent, in order, and where r3 stood ----

// A record sent: r3 at the feed's base (slot 1) and no close since the
// feed armed (a feed armed after a close is on that close).
@trusted("mc harness") fn mf_at_base() -> u64 {
    if d3s_top != MF_BASE || d3s_bn != d3sf_bn {
        mc_fail(4, d3s_top, d3sf_fed);
    }
    return 0;
}

// node/state_disk3_kid.tl ovl_load: the write set's n bytes at p loaded
// into the open block; while d3sf_load adopts the feed, the replay's check
// (d3sf_replayed over every record's bytes), else the bytes read.
@trusted("mc harness: model of node/state_disk3_kid.tl ovl_load: the bytes it reads") fn ovl_load(p: u64, n: u64) -> IfRes {
    mf_loads = wadd(mf_loads, 1);
    if d3sf_adgen != 0 {
        d3sf_replayed(d3_raw(p, n), n, 0, n);
        return IfRes.Ok;
    }
    let i = 0;
    let x = 0;
    while i + 8 <= n && i < 1024 fuel 128 {
        x = wadd(x, mc_hld(p + i));
        i = i + 8;
    }
    return IfRes.Ok;
}

@trusted("mc harness: r3_delacct's record") @span(hk, 32) fn r3_delacct(p: u64, hk: u64) -> u64 {
    mf_at_base();
    mf_sent = wadd(mf_sent, 1);
    mf_ssum = mc_mix(wadd(mf_ssum, load64(hk)));
    return 0;
}

@trusted("mc harness: r3_acct's record (the balance read from the record)") @span(hk, 32, bal, 32, ch, 32, sr, 32) fn r3_acct(p: u64, hk: u64, nonce: u64, bal: u64, ch: u64, sr: u64) -> u64 {
    mf_at_base();
    mf_sent = wadd(mf_sent, 1);
    mf_ssum = mc_mix(wadd(mf_ssum, load64(hk) ^ nonce ^ mc_hld(bal)));
    return 0;
}

@trusted("mc harness: r3_slot's record (the value read from the record)") @span(hk, 32, hs, 32, val, 32) fn r3_slot(p: u64, hk: u64, hs: u64, val: u64) -> u64 {
    mf_at_base();
    mf_sent = wadd(mf_sent, 1);
    mf_ssum = mc_mix(wadd(mf_ssum, load64(hk) ^ load64(hs) ^ mc_hld(val)));
    return 0;
}

// ---- the plan: the records W's build writes ----

@trusted("mc harness") fn mf_rsz(kind: u64) -> u64 {
    if kind == 5 {
        return 176;
    }
    if kind == 6 {
        return 160;
    }
    return 64;
}

// Record r's word i (word 0 its kind; every other word nonzero, so the
// kind 5 record is an account, not a destroy).
@trusted("mc harness") fn mf_word(r: u64, i: u64) -> u64 {
    if i == 0 {
        return mf_rk[r];
    }
    return wadd(wmul(wadd(r, 1), 0x100000001), wmul(i, 0x9E3779B9));
}

// Record r at a, word by word (st 1: through the hooks, W's build; 0: raw,
// the run root's plan).
@trusted("mc harness: a record of the plan at a") fn mf_put(a: u64, r: u64, st: u64) -> u64 {
    let n = mf_rsz(mf_rk[r]) / 8;
    let i = 0;
    while i < n && i < 22 fuel 22 {
        if st == 1 {
            mc_hst(a + 8 * i, mf_word(r, i));
        } else {
            store64(a + 8 * i, mf_word(r, i));
        }
        i = i + 1;
    }
    return 0;
}

// What the r3 records above take of record r (as d3sf_send reads it).
@trusted("mc harness") fn mf_key(r: u64) -> u64 {
    let k = mf_rk[r];
    if k == 7 {
        return mf_word(r, 4);
    }
    if k == 5 {
        return mf_word(r, 18) ^ mf_word(r, 4) ^ mf_word(r, 6);
    }
    return mf_word(r, 12) ^ mf_word(r, 16) ^ mf_word(r, 8);
}

// node/state_disk3_kid.tl ovl_cx_dump (d3r_cx_dump): chunk mf_c's records
// at out (cap bytes), through the hooks; in S 3 the last chunk does not
// fit (D3C_WS_NONE).
@trusted("mc harness: model of node/state_disk3_kid.tl ovl_cx_dump") fn ovl_cx_dump(out: u64, cap: u64, hk: u64) -> u64 {
    let c = mf_c;
    if c == 0 || c > MF_NC {
        mc_fail(9, 4, c);
        return 0;
    }
    if (mf_s == 3 && c == MF_NC) || (mf_s == 4 && c == 1) {
        mf_nrec = 0;
        return 18446744073709551615;
    }
    let n = wsub(mf_ce[c], mf_ce[c - 1]);
    if n > cap {
        mc_fail(9, 5, c);
    }
    let r = mf_cn[c - 1];
    let o = 0;
    while r < mf_cn[c] && r < MF_NR fuel MF_NR {
        mf_put(out + o, r, 1);
        o = wadd(o, mf_rsz(mf_rk[r]));
        r = r + 1;
    }
    mf_nrec = wsub(mf_cn[c], mf_cn[c - 1]);
    return n;
}

// Chunk mf_c's bytes (tests/conc/d3sf_m_early.files: W's D3B_WEND stored
// before them).
@trusted("mc harness") fn mf_csz() -> u64 {
    if mf_c == 0 || mf_c > MF_NC {
        return 0;
    }
    return wsub(mf_ce[mf_c], mf_ce[mf_c - 1]);
}

// node/state_disk3_kid.tl ovl_dump: the whole write set from the area's
// start, destroys first, then accounts, then slots (d3r's order, not the
// chunks').
@trusted("mc harness: model of node/state_disk3_kid.tl ovl_dump") fn ovl_dump(d32: u64, out: u64, cap: u64) -> u64 {
    let o = 0;
    let pass = 0;
    while pass < 3 fuel 3 {
        let want = 7;
        if pass == 1 {
            want = 5;
        } else if pass == 2 {
            want = 6;
        }
        let r = 0;
        while r < MF_NR fuel MF_NR {
            if mf_rk[r] == want {
                mf_put(out + o, r, 1);
                o = wadd(o, mf_rsz(want));
            }
            r = r + 1;
        }
        pass = pass + 1;
    }
    return o;
}

// ---- W ----

// W's chunk c on the real d3b_chunk (d3b_wset for the last); not trusted, so
// the mapping's span (pr_fxm) reaches the copy's mem_sl checks from here
fn mf_chunk(c: u64) -> u64 {
    let h = pr_fxm();
    mf_c = c;
    if c == MF_NC {
        let cap = PR_FX_SZ - PR_FX_HDR - PR_FX_RAW;
        if d3b_wset(h, cap) > cap {
            mf_wfail = 1;
        }
    } else {
        d3b_chunk(h);
    }
    if d3b_x[4] == 1 && (d3b_x[5] != mf_ce[c] || d3b_x[7] != mf_ch[c]) {
        mc_fail(2, c, d3b_x[5]);
    }
    return 0;
}

@trusted("mc harness: the build worker W") fn mf_w() -> u64 {
    let h = pr_fxm();
    let c = 1;
    while c <= MF_NC fuel MF_NC {
        // (ovl_pw_tick: no chunk once they are void)
        if c == MF_NC || d3b_x[4] == 1 {
            mf_chunk(c);
        }
        mc_yield(0);
        c = c + 1;
    }
    // d3b_job: D3B_ST (2 built, 3 failed), D3B_DONE (the generation) last,
    // then its wake
    let st = 2;
    if mf_wfail == 1 {
        st = 3;
    }
    mc_hst(h + D3B_ST, st);
    mc_hst(h + D3B_DONE, 1);
    mc_wake(0, h + D3B_DONE, 1);
    return 0;
}

// ---- L ----

// The entries d3sf_resend sends again for the records fed up to end (its
// two passes over them: destroys to rebuild, then accounts and slots at
// the table's values), as the stubs above give them.
@trusted("mc harness") fn mf_resent(end: u64) -> u64 {
    let x = 0;
    let pass = 0;
    while pass < 2 fuel 2 {
        let r = 0;
        while r < MF_NR fuel MF_NR {
            let k = mf_rk[r];
            if wadd(mf_ro[r], mf_rsz(k)) <= end {
                let a = mf_word(r, 1) & 4294967295;
                let e = 0;
                if pass == 0 && k == 7 {
                    e = (a & D3S_E) | D3S_RB;
                } else if pass == 1 && k == 5 {
                    e = a & D3S_E;
                } else if pass == 1 && k == 6 {
                    e = ((a ^ (mf_word(r, 4) & 4294967295)) & D3S_E) | D3S_SLOT;
                }
                if e != 0 {
                    x = mc_mix(wadd(x, e));
                }
            }
            r = r + 1;
        }
        pass = pass + 1;
    }
    return x;
}

// One of L's feeds (ovl_pw_feed); a live feed it ended must have sent the
// keys of exactly the records it fed again (d3sf_undo).
@trusted("mc harness: L's ovl_pw_feed and its checks") fn mf_feed(h: u64) -> u64 {
    let live = d3sf_tok[0];
    let pf = d3sf_fed;
    mf_rsum = 0;
    ovl_pw_feed();
    if live != 0 && d3sf_tok[0] == 0 && mf_rsum != mf_resent(pf) {
        mc_fail(6, pf, mf_rsum);
    }
    return mf_check(h);
}

// After one of L's feeds: D3B_WEND read again (forward only), and a live
// feed's bytes a published chunk's, at W's hash over them.
@trusted("mc harness: L's checks after ovl_pw_feed") fn mf_check(h: u64) -> u64 {
    let we = mc_hld(h + D3B_WEND);
    if we < mf_we {
        mc_fail(3, we, mf_we);
    }
    mf_we = we;
    if d3sf_tok[0] == 0 {
        return 0;
    }
    if d3sf_fed > we {
        mc_fail(1, d3sf_fed, we);
    }
    let c = 0;
    while c <= MF_NC fuel 4 {
        if mf_ce[c] == d3sf_fed {
            if d3sf_h != mf_ch[c] {
                mc_fail(1, d3sf_fed, d3sf_h);
            }
            return 0;
        }
        c = c + 1;
    }
    mc_fail(1, d3sf_fed, 1);
    return 0;
}

@trusted("mc harness: the validator L") fn mf_l() -> u64 {
    let h = pr_fxm();
    let i = 0;
    while i < mf_k && i < 8 fuel 8 {
        mf_feed(h);
        if i == 1 && mf_s == 1 {
            d3s_top = 2;                    // r3 and the node moved off the base
            mf_ntop = 2;
        } else if i == 1 && mf_s == 2 {
            d3s_bn = wadd(d3s_bn, 1);       // r3 closed
        }
        mc_yield(0);
        i = i + 1;
    }
    let it = 0;
    while mc_hld(h + D3B_DONE) == 0 && it < 64 fuel 64 {
        mf_feed(h);
        mc_wait(0, h + D3B_DONE, 0, 0);
        it = it + 1;
    }
    // the take (d3b_take1): its last feed, then the load through d3sf_load
    // on a block opened on the base unless the chunks are void
    mf_feed(h);
    let fed = d3sf_fed;
    let fh = d3sf_h;
    if mf_s == 0 {
        let wh = mc_hld(h + D3B_WH);
        if d3sf_tok[0] == 0 || fed != mf_ce[MF_NC] || fh != wh || mf_sent != MF_NR || mf_ssum != mf_esum {
            mc_fail(5, fed, mf_sent);
        }
    }
    let we = mc_hld(h + D3B_WEND);
    let st = mc_hld(h + D3B_ST);
    mf_open = MF_OPEN;
    let live = d3sf_tok[0];
    let ad = d3sf_n[4];
    let nl = 1;
    mf_rsum = 0;
    if st == 3 {
        // the job failed: L builds the block itself, nothing is loaded
        nl = 0;
    } else if we != D3B_WVOID {
        if d3sf_load(h + PR_FX_HDR + PR_FX_RAW, we, 1) != IfRes.Ok {
            mc_fail(5, we, 1);
        }
    } else {
        if ovl_load(h + PR_FX_HDR + PR_FX_RAW, 0) != IfRes.Ok {
            mc_fail(5, we, 3);
        }
    }
    let adopted = wsub(d3sf_n[4], ad);
    if d3sf_tok[0] != 0 || mf_loads != nl {
        mc_fail(5, mf_loads, 2);
    }
    if live != 0 && adopted == 0 && mf_rsum != mf_resent(fed) {
        mc_fail(6, fed, mf_rsum);
    }
    if mf_s == 0 {
        // the feed adopted: r3 at the open block, nothing sent again
        if adopted != 1 || d3s_top != MF_OPEN || mf_rs != 0 {
            mc_fail(5, adopted, d3s_top);
        }
        mc_result(mc_mix(wadd(mc_mix(wadd(fed, fh)), mf_ssum)));
        return 0;
    }
    if mf_s != 2 && adopted != 0 {
        mc_fail(5, adopted, mf_s);
    }
    mc_result(d3sf_tok[0]);
    return 0;
}

// ---- the run ----

@trusted("mc harness: the run root's setup: the plan, the job's header as d3b_post leaves it, L's knobs and r3 at the base, W's chunks begun (d3b_build)") fn mch_setup() -> u64 {
    pr_fx = xo_map(PR_FX_SZ, XO_POP);
    let h = pr_fx;
    // the plan: chunk 1 records 0 (7) and 1 (6), chunk 2 record 2 (5),
    // chunk 3 record 3 (7)
    mf_rk[0] = 7;
    mf_rk[1] = 6;
    mf_rk[2] = 5;
    mf_rk[3] = 7;
    mf_cn[0] = 0;
    mf_cn[1] = 2;
    mf_cn[2] = 3;
    mf_cn[3] = 4;
    let e = bufaddr(mf_exp);
    let o = 0;
    let r = 0;
    mf_esum = 0;
    while r < MF_NR fuel MF_NR {
        mf_ro[r] = o;
        mf_put(e + o, r, 0);
        o = wadd(o, mf_rsz(mf_rk[r]));
        mf_esum = mc_mix(wadd(mf_esum, mf_key(r)));
        r = r + 1;
    }
    let c = 0;
    mf_ce[0] = 0;
    mf_ch[0] = D3SF_H0;
    while c < MF_NC fuel MF_NC {
        c = c + 1;
        let l = mf_cn[c] - 1;
        mf_ce[c] = mf_ro[l] + mf_rsz(mf_rk[l]);
        mf_ch[c] = d3sf_mix(D3SF_H0, e, 512, 0, mf_ce[c]);
    }
    // d3b_post: the chunks' words zeroed, the generation
    store64(h + D3B_WEND, 0);
    store64(h + D3B_WN, 0);
    store64(h + D3B_WH, 0);
    store64(h + D3B_WCN, 0);
    store64(h + D3B_WGEN, 1);
    store64(h + D3B_DONE, 0);
    store64(h + D3B_ST, 0);
    mf_wfail = 0;
    d3b_v[2] = 1;
    // L: TL_D3_PWCH=1, TL_D3SF=1, r3 up at the base (slot 1), no feed
    d3b_x[0] = 1;
    d3b_x[1] = 1;
    d3b_sf[0] = 1;
    d3b_sf[1] = 0;
    d3b_sf[3] = 0;
    d3sf_on = 1;
    d3s_up = 1;
    d3s_top = MF_BASE;
    mf_ntop = MF_BASE;
    mf_open = V3T_NONE;
    mf_loads = 0;
    mf_sent = 0;
    mf_ssum = 0;
    mf_we = 0;
    // W: d3b_build's chunks begun (hashed keys)
    d3b_x[2] = 1;
    d3b_x[4] = 1;
    d3b_x[5] = 0;
    d3b_x[6] = 0;
    d3b_x[7] = D3SF_H0;
    d3b_x[8] = 0;
    mf_c = 0;
    mc_shared(h + D3B_WEND, D3B_WCN + 8 - D3B_WEND);
    mc_shared(h + D3B_DONE, 16);
    mc_data(h + PR_FX_HDR + PR_FX_RAW, MF_AREA);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mf_l();
    }
    return mf_w();
}

// mc_d3sf S K PB RUNS TOUT
@trusted("mc harness: the arguments, the exploration") fn mf_main() -> u64 {
    mf_s = mv_argnum(1, 0);
    mf_k = mv_argnum(2, 2);
    let pb = mv_argnum(3, 2);
    let runs = mv_argnum(4, 1000000);
    let tout = mv_argnum(5, 0);
    if mf_s > 4 || mf_k < 2 || mf_k > 8 {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(4);
    }
    return r;
}

fn main() -> u64 {
    return mf_main();
}
