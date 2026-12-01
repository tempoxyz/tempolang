// state_disk3_pwr.tl: the build worker's copy of the validator's pool
// (TL_D3_PWSEL, node/state_disk3_pws.tl; prefix d3q_): the shared region's
// layout, the difference the validator L writes at each post (d3q_diff)
// and the worker W applies to its own mempool before the job (d3q_apply),
// and the counters. It reads and writes node/mempool.tl's state alone (its
// ring, entries and sender cache), so drivers/node_d3q_rep.tl tests it with
// the mempool only (tests/node/state_disk3/run.sh, PWSEL_ONLY=1).

@deterministic;

// What W holds at a slot, as L last shipped it: nothing, the entry (L
// had not classified it), or the entry with L's classification shipped.
enum D3qSh {
    None,
    Have,
    Ok,
}
// W: whether L had classified the entry W holds at a slot.
enum D3qLok {
    No,
    Yes,
}
// L: whether the next diff starts with a RESET (W's copy unknown).
enum D3qRs {
    Fresh,
    Need,
}
var d3q_g: u64;                       // the shared region (d3q_pre), 0 none
var d3q_sh: [u64; MP_N];              // L: the hash key W holds at each slot
var d3q_sf: [D3qSh; MP_N];            // L: and what it holds there
var d3q_lok: [D3qLok; MP_N];          // W: L had classified it
var d3q_rs: D3qRs;
var d3q_ck: u64;                      // L: its live set's checksum at the post
// L: the fork + 1 of the classification W holds at each slot as L shipped
// it (0: none: node/state_disk3_pws.tl d3q_cdiff ships the entry's next),
// and the hash key it is of; cleared wherever the slot's entry is shipped
// again (DEL, ADD, RESET)
var d3q_chf: [u64; MP_N];
var d3q_chk: [u64; MP_N];
// d3q_c, the counters (the PQ line): 0 jobs posted with W's selection, 1
// taken, 2 diffs that did not fit or were lost (resync), 3 entries
// shipped (ADD), 4 takes refused: a selected entry changed since the post,
// 5 shadow mismatches, 6 W's checksum not L's, 7 drops applied, 8 drops
// listed, 9 W's empty selections, 10 sum post us, 11 sum W's job us
// (pickup to done), 12 sum take us, 13 sum W's apply us, 14 sum W's
// selection us, 15 sum L's wait us, 16 txs taken, 17 resets shipped, 18
// diff bytes, 19 classification records shipped (node/state_disk3_pws.tl),
// 20 W's misses taken, 21 filled
var d3q_c: [u64; 24];

// Region layout (bytes).
const D3Q_SZ = 178782208;             // 1 MiB of words and lists, the diff's 64 MiB, 1 MiB (D3Q_RJA), the classifications (D3Q_CA), then W's misses (D3Q_MA)
const D3Q_XA = 4096;                  // the extra data (D3Q_XMAX)
const D3Q_XMAX = 16384;
const D3Q_SA = 32768;                 // W: the selection, 16 bytes each (slot | len << 20, hash key)
const D3Q_DA = 557056;                // W: the drops, 16 bytes each (slot, hash key), PR_DLN at most
const D3Q_FA = 1048576;               // L: the diff
const D3Q_FMAX = 67108864;
const D3Q_RJA = 68157440;             // L: its recovery ring's job positions (node/propose.tl rcw_jp, MP_N words)
const D3Q_CA = 69206016;              // L: its classification records (node/state_disk3_pws.tl d3q_cdiff)
const D3Q_CMAX = 109051904;           // MP_N records of D3Q_CRMAX bytes
const D3Q_CRMAX = 832;
const D3Q_MA = 178257920;             // W: the committed reads its job found outside L's table (node/state_disk3_rd.tl d3r_tmb: D3R_TMB bytes)
// L's job words
const D3Q_SEL = 0;                    // 1: W selects
const D3Q_PROV = 8;                   // 1: the parent's hash is not known (no BLOCKHASH of it)
const D3Q_TS = 16;                    // the header timestamp (ms)
const D3Q_VIEW = 24;
const D3Q_NANC = 32;                  // pr_nanc
const D3Q_BMS = 40;                   // vt_build_ms
const D3Q_SMS = 48;                   // vt_sel_ms
const D3Q_XNS = 56;                   // pr_xns
const D3Q_ZNS = 64;                   // pr_zns
const D3Q_MNS = 72;                   // pr_mns
const D3Q_T0 = 80;                    // pr_t0 (imp_now_ms)
const D3Q_EPOCH = 88;                 // vt_ctx_epoch
const D3Q_PVIEW = 96;                 // vt_ctx_pview
const D3Q_LEADER = 104;               // vt_ctx_leader (32)
const D3Q_XN = 136;                   // vt_extra_n
const D3Q_CQ = 144;                   // the classification frontier (a ring position)
const D3Q_NOW = 152;                  // mp_now
const D3Q_DN = 160;                   // the diff's bytes
const D3Q_HEAD = 168;                 // mp_head, mp_tail, mp_live after it
const D3Q_TAIL = 176;
const D3Q_LIVE = 184;
const D3Q_CK = 192;                   // L's checksum
const D3Q_STRICT = 200;               // pr_strict
const D3Q_RN = 208;                   // rcw_n (0: no recovery workers, D3Q_RJA unwritten)
const D3Q_RPOST = 216;                // rcw_post
const D3Q_CON = 224;                  // 1: the classification records follow (TL_D3_PWCLS)
const D3Q_CN = 232;                   // their bytes
const D3Q_CCK = 240;                  // L's checksum of the classifications W holds
// W's result words
const D3Q_WN = 512;                   // selected
const D3Q_WDN = 520;                  // drops listed
const D3Q_WCK = 528;                  // W's checksum
const D3Q_WWHY = 536;                 // 0, or what failed (D3B_WHY's codes past 7: 8 replica, 9 nothing selected, 10 the block)
const D3Q_WMNS = 544;                 // W's pr_mns after the selection
const D3Q_WAUS = 552;                 // apply us
const D3Q_WSUS = 560;                 // classification + selection + block us
const D3Q_WSEL = 568;                 // W's pr_selcap
const D3Q_WBH = 576;                  // 1: the execution read the parent's hash (BLOCKHASH guard)
const D3Q_WCAP = 584;                 // its selection's cap stops (vt_n_sel_cap, vt_n_sel_full, vt_n_sel_slow: 3 words)
// W's split of the job (D3Q_WQN words from D3Q_WQ, the PQW line): 0 its
// classification us (d3q_wcls), 1 pr_fee_own us, 2 pr_sel_run us, 3 of
// it the lanes' nonce reads (PR_G_LRES, sampled), 4 pr_block and the
// hints us, 5 entries W classified itself, 6 classifications installed
// from L's records, 7 their install us, 8..11 the merge's state checks
// by kind (node/propose.tl PR_RD_*: nonce, seen, fee, key), 12..15 their
// us (sampled), 16 committed reads in the selection (node/
// state_disk3_rd.tl d3r_stat 0: past W's base layer), 17 of them the
// epoch cache's, 18 the store's, 19 W's live entries, 20 its lanes, and
// the selection's counts (node/propose.tl vt_n_build_*): 21 stale, 22
// parked behind a gap, 23 held for the fee, 24 for the base fee, 25 for
// time or expired, 26 left out for gas; of W's classifications 27 the
// sender a recovery worker's, 28 the whole classification a worker's
// (node/admok.tl), 29 senders recovered in a batch
const D3Q_WQ = 640;
const D3Q_WQN = 30;
const D3Q_WCCK = 1024;                // W's checksum of the classifications it holds
const D3Q_WMN = 1032;                 // W: its misses at D3Q_MA
// a diff record's kind (its first word's top byte; the slot below)
enum D3qOp {
    End,
    Del,
    Add,
    Ok,
    Reset,
}

@span(return, D3Q_SZ) fn d3q_m() -> u64 {
    if d3q_g == 0 {
        exit(95);
    }
    return d3q_g;
}

// The ring position of live slot s (between mp_head and mp_tail).
@total fn d3q_pos(s: u64) -> u64 {
    return wadd(mp_head, wsub(s, mp_slot(mp_head)) & (MP_N - 1));
}

// A live slot's share of the checksum.
@total fn d3q_mix(h64: u64, s: u64) -> u64 {
    return h64 ^ wmul(wadd(s, 1), 0x9e3779b97f4a7c15);
}

// L: what W holds is the pool now (W is forked from it next).
fn d3q_rinit() -> u64 {
    let s = 0;
    while s < MP_N fuel MP_N {
        if mp_st[s] == MpState.Free {
            d3q_sf[s] = D3qSh.None;
        } else {
            d3q_sh[s] = mp_h64[s];
            d3q_sf[s] = D3qSh.Have;
            if mp_st[s] == MpState.Ok {
                d3q_sf[s] = D3qSh.Ok;
            }
        }
        s = s + 1;
    }
    d3q_rs = D3qRs.Fresh;
    return 0;
}

// The sender L's cache holds for slot s into the 48 bytes at o (sender 20,
// keychain flag at 20, inner signature type at 21, access key 20 at 24):
// 2, else 0 (none).
@span(o, 48) fn d3q_snd(s: u64, o: u64) -> u64 {
    if sc_get(mp_hash_of(s)) == 0 {
        return 0;
    }
    let e = sc_slot(mp_hash_of(s));            // the entry sc_get found
    mem_copy(o, mem_sl(e, SC_SZ, 32, 20), 20);
    store8(o + 20, mem_ld8(e, SC_SZ, 52));
    store8(o + 21, mem_ld8(e, SC_SZ, 53));
    mem_copy(o + 24, mem_sl(e, SC_SZ, 56, 20), 20);
    return 2;
}

// L: the pool's difference from what W holds, into the region's diff, and
// its head, tail, live count and checksum. 1, else 0 (it did not fit:
// the next diff resyncs).
fn d3q_diff() -> u64 {
    let g = d3q_m();
    let o = 0;
    if d3q_rs == D3qRs.Need {
        store64(mem_sl(g, D3Q_SZ, D3Q_FA, 8), D3qOp.Reset << 56);
        o = 8;
        let z = 0;
        while z < MP_N fuel MP_N {
            d3q_sf[z] = D3qSh.None;
            d3q_chf[z] = 0;
            z = z + 1;
        }
        d3q_c[17] = wadd(d3q_c[17], 1);
    }
    d3q_rs = D3qRs.Need;                       // until this diff is complete
    // the slots W holds that L dropped or replaced
    let s = 0;
    while s < MP_N fuel MP_N {
        if d3q_sf[s] != D3qSh.None && (mp_st[s] == MpState.Free || mp_h64[s] != d3q_sh[s]) {
            if wadd(o, 16) > D3Q_FMAX {
                return 0;
            }
            let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 16);
            store64(r, (D3qOp.Del << 56) | s);
            store64(r + 8, d3q_sh[s]);
            o = wadd(o, 16);
            d3q_sf[s] = D3qSh.None;
            d3q_chf[s] = 0;
        }
        s = s + 1;
    }
    // the entries W lacks, and those L classified since
    let ck = 0;
    let live = 0;
    let na = 0;
    s = 0;
    while s < MP_N fuel MP_N {
        let st = mp_st[s];
        if st != MpState.Free {
            live = wadd(live, 1);
            ck = wadd(ck, d3q_mix(mp_h64[s], s));
            let lok = 0;
            if st == MpState.Ok {
                lok = 1;
            }
            if d3q_sf[s] == D3qSh.None {
                let n = mp_len[s];
                if n == 0 || n > MP_MAXTX {
                    return 0;
                }
                let w = 120 + (n + 7) / 8 * 8;
                if wadd(o, w) > D3Q_FMAX {
                    return 0;
                }
                let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), w);
                store64(r, (D3qOp.Add << 56) | s);
                store64(r + 8, d3q_pos(s));
                store64(r + 16, mp_t[s]);
                store64(r + 24, n);
                mem_copy(r + 40, mp_hash_of(s), 32);
                let fl = lok | d3q_snd(s, mem_sl(r, w, 72, 48));
                store64(r + 32, fl);
                mem_copy(mem_sl(r, w, 120, n), mp_raw_of(s, n), n);
                o = wadd(o, w);
                d3q_sh[s] = mp_h64[s];
                d3q_sf[s] = D3qSh.Have;
                if lok == 1 {
                    d3q_sf[s] = D3qSh.Ok;
                }
                d3q_chf[s] = 0;
                na = wadd(na, 1);
            } else if lok == 1 && d3q_sf[s] == D3qSh.Have {
                if wadd(o, 72) > D3Q_FMAX {
                    return 0;
                }
                let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 72);
                store64(r, (D3qOp.Ok << 56) | s);
                store64(r + 8, mp_h64[s]);
                store64(r + 16, d3q_snd(s, mem_sl(r, 72, 24, 48)));
                o = wadd(o, 72);
                d3q_sf[s] = D3qSh.Ok;
            }
        }
        s = s + 1;
    }
    store64(g + D3Q_DN, o);
    store64(g + D3Q_HEAD, mp_head);
    store64(g + D3Q_TAIL, mp_tail);
    store64(g + D3Q_LIVE, live);
    store64(g + D3Q_NOW, mp_now);
    store64(g + D3Q_CK, ck);
    d3q_ck = ck;
    d3q_rs = D3qRs.Fresh;
    d3q_c[3] = wadd(d3q_c[3], na);
    d3q_c[18] = wadd(d3q_c[18], o);
    return 1;
}

// W: the job's diff applied to its pool. 0, else 8 (its pool is not L's).
const D3Q_RECS = 8388608;             // records a diff holds at most (D3Q_FMAX / 8)
fn d3q_apply() -> u64 {
    let g = d3q_m();
    let dn = load64(g + D3Q_DN);
    if dn > D3Q_FMAX {
        return 8;
    }
    mp_tr = 0;
    let o = 0;
    let c = 0;
    while o < dn && c < D3Q_RECS fuel D3Q_RECS {
        c = c + 1;
        if wadd(o, 8) > dn {
            return 8;
        }
        let op = load64(mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 8));
        let k = D3qOp(op >> 56);
        let s = op & 4294967295;
        if k == D3qOp.Reset {
            let z = 0;
            while z < MP_N fuel MP_N {
                if mp_st[z] != MpState.Free {
                    mp_drop(z);
                }
                d3q_lok[z] = D3qLok.No;
                z = z + 1;
            }
            o = wadd(o, 8);
            continue;
        }
        if s >= MP_N {
            return 8;
        }
        if k == D3qOp.Del {
            if wadd(o, 16) > dn {
                return 8;
            }
            let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 16);
            if mp_st[s] != MpState.Free && mp_h64[s] == load64(r + 8) {
                mp_drop(s);
            }
            d3q_lok[s] = D3qLok.No;
            o = wadd(o, 16);
        } else if k == D3qOp.Add {
            if wadd(o, 120) > dn {
                return 8;
            }
            let r0 = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 120);
            let q = load64(r0 + 8);
            let n = load64(r0 + 24);
            let fl = load64(r0 + 32);
            if n == 0 || n > MP_MAXTX || mp_slot(q) != s || q >= MP_NONE - 1 {
                return 8;
            }
            let w = 120 + (n + 7) / 8 * 8;
            if wadd(o, w) > dn {
                return 8;
            }
            let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), w);
            if mp_st[s] != MpState.Free {
                mp_drop(s);
            }
            mp_head = q;
            mp_tail = q;
            mp_now = load64(r + 16);
            mp_hh_pre = mem_sl(r, w, 40, 32);
            let ok = 0;
            if mp_add(mem_sl(r, w, 120, n), n) == 1 {
                ok = 1;
            }
            mp_hh_pre = 0;
            if ok == 0 || mp_st[s] != MpState.New {
                return 8;
            }
            d3q_lok[s] = D3qLok.No;
            if (fl & 1) == 1 {
                d3q_lok[s] = D3qLok.Yes;
            }
            if (fl & 2) == 2 {
                sc_put(mem_sl(r, w, 40, 32), mem_sl(r, w, 72, 20), mem_ld8(r, w, 92), mem_ld8(r, w, 93), mem_sl(r, w, 96, 20));
            }
            o = wadd(o, w);
        } else if k == D3qOp.Ok {
            if wadd(o, 72) > dn {
                return 8;
            }
            let r = mem_sl(g, D3Q_SZ, wadd(D3Q_FA, o), 72);
            if mp_st[s] != MpState.Free && mp_h64[s] == load64(r + 8) {
                d3q_lok[s] = D3qLok.Yes;
                if (load64(r + 16) & 2) == 2 {
                    sc_put(mp_hash_of(s), mem_sl(r, 72, 24, 20), mem_ld8(r, 72, 44), mem_ld8(r, 72, 45), mem_sl(r, 72, 48, 20));
                }
            }
            o = wadd(o, 72);
        } else {
            return 8;
        }
    }
    if o < dn {
        return 8;
    }
    let hd = load64(g + D3Q_HEAD);
    let tl = load64(g + D3Q_TAIL);
    if hd > tl || tl - hd > MP_N {
        return 8;
    }
    mp_head = hd;
    mp_tail = tl;
    mp_live = load64(g + D3Q_LIVE);
    mp_now = load64(g + D3Q_NOW);
    let ck = 0;
    let live = 0;
    let z = 0;
    while z < MP_N fuel MP_N {
        if mp_st[z] != MpState.Free {
            live = wadd(live, 1);
            ck = wadd(ck, d3q_mix(mp_h64[z], z));
        }
        z = z + 1;
    }
    store64(g + D3Q_WCK, ck);
    if live != mp_live || ck != load64(g + D3Q_CK) {
        return 8;
    }
    return 0;
}

