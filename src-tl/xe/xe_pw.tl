// xe_pw.tl: party writes (prefix pw_): x3_put_nonce_at's writes of nonce
// records that exist (each evicted hash's seen entry zeroed, each held
// ring slot's new hash: X3_TFL 1, the records the slot's handles name,
// xe_x3.tl x3_hdl) split over the caller and N helper processes, the
// parties of a post (the caller party 0, helper w party w + 1).
//
// Off unless TL_PW=<n> (1 .. PW_MAX helpers) is set; off, every entry point
// returns at once and nothing is mapped or forked. Callers: the process
// that owns store/state.tl's tables (the leader, or xe_x4.tl's state
// process under TL_XE_S, or a follower's streamed verify) calls pw_start
// once, before its blocks, to fork its helpers over the tables' slot slab,
// journal and dirty slots' list (shared at startup under TL_PW: store/
// state.tl st_pa_early); then
// per segment pw_post(h0, h, nm) (XE_U64: not posted, the caller writes
// the records itself) and pw_join() (the records the parties wrote).
//
// A record goes to one party, by its slab index (pw_part), so a record two
// positions write (a hash evicted from two ring slots) has one writer, in
// position order. Every party walks the whole segment, counts each party's
// records, takes its own and writes them through store/state.tl st_pa_put,
// which checks the handle is the record of that slot (else the write is
// handed back: the party's list, which the caller writes the usual way in
// pw_join) and journals the old value into the party's range of the
// journal (ranges in party order, each as long as the party's count). With
// r3's early stream on (store/state_r3.tl sr3_pa_ok) a party stages each
// record it newly dirties for r3 instead of marking it, and pw_join streams
// the staging, so the caller never reads a record another core just wrote
// (on the leader that read took sr3_stream1 from 3.6% to 12.3%). pw_join
// closes the journal's and the dirty list's gaps (st_pa_move, st_pa_close)
// and writes the handed-back records. The writes are the sequential pass's.
//
// Inputs the helpers read must be shared mappings made before pw_start's
// fork: the scratch lines (x3_tsm), the key caches and the ring handles
// (x3_hdm: pw_pre maps them shared, before their first use), and each
// position's record (admission's slab by the refs the caller posts, or a
// peer block's shared records, xe_x3.tl x3_vmap). A helper that dies during
// a post halts the caller (its writes and journal entries are not known).
// node/propose.tl pr_fork builds in this process while the tables are
// shared (pw_live).

@deterministic;

const PW_MAX = 8;                  // helpers at most
const PW_SHB = 8388608;            // the region (mapped shared by pw_start)
const PW_C_REQ = 0;                // caller: helper w's post (sequence), in its 256-byte line at 256 w
const PW_C_DONE = 64;              // helper w: the last post it answered
const PW_SPIN = 4096;              // the caller's spins before it sleeps on a helper
const PW_H0 = 2048;                // the post: its first position
const PW_H = 2056;                 // its end
const PW_J0 = 2064;                // the journal's end at the post (the first party's first entry)
const PW_D0 = 2072;                // the dirty slots' list's end at the post
const PW_SN = 2080;                // the slab's records at the post
const PW_JEP = 2088;               // the journal's epoch
const PW_A = 2096;                 // the NonceManager's account record
const PW_NP = 2104;                // the parties
const PW_STG = 2112;               // 1 or 2: the records go to r3 from the staging (2: the catch-up list full, no marks), 0 marked dirty
const PW_R = 2304;                 // party q's answer at PW_R + 64 q: 0 entries journaled, 8 dirty listed (or staged), 16 handed back
const PW_FB = 659456;              // party q's handed-back writes at PW_FB + PW_FBQ q (position << 1 | kind)
const PW_FBQ = 32768;              // PW_FBN * 8
const PW_FBN = 4096;
const PW_VM = 2120;                // 1: the records are a peer block's (xe_x3.tl x3_vm: its shared arena), 0 admission's by the refs
const PW_REFS = 1048576;           // position i's ref (u32) at PW_REFS + 4 i (PW_VM 0)
const PW_ST = 2097152;             // the staging: 80 bytes a record (store/state.tl st_pa_put), party q's from its count's prefix
const PW_MIN = 4096;               // smaller segments stay on the caller
const PW_PF = 8;                   // a party's prefetch distance over its records
var pw_k: [u8; 8] = "TL_PW=";
machine PwOn {
    Off, On;
    Off -> On;
}
var pw_on: PwOn;                   // On: the tables shared and the helpers forked (pw_start)
machine PwPost {
    Idle, Posted;
    * -> Idle;
    Idle -> Posted;
}
var pw_pst: PwPost;                // caller: a post waiting for pw_join
@span(PW_SHB) var pw_sh: u64;       // the region (0: none)
var pw_nw: u64;                    // helpers forked
var pw_pid: [u64; 8];              // helper w's pid (0: dead or never forked)
var pw_seq: u64;
var pw_hdm: u64;                   // the shared x3_hdm_p pw_pre made (0: none)
var pw_pnm: [u8; 20];              // the post's NonceManager address
var pw_p_t0: u64;                  // the post's clock
var pw_n_job: u64;                 // caller: posts
var pw_n_wus: u64;                 // caller: us waited for the helpers
var pw_n_us: u64;                  // caller: us from post to join's end
var pw_n_fb: u64;                  // caller: writes handed back
var pw_n_stg: u64;                 // caller: posts whose records went to r3 from the staging
var pw_why: u64;                   // caller: the last reason a post did not run (1 off, 3 small, 4 no account, 5 no room)
var pw_cnt: [u64; 9];              // a party's walk: each party's records
var pw_s: [u64; 65536];            // and its own: the record
var pw_i: [u64; 65536];            // and position << 1 | kind (0 the evicted seen entry, 1 the ring slot)
var pw_z: [u8; 32];                // zero

// TL_PW's helpers (0: off).
fn pw_env() -> u64 {
    let n = imp_env(bufaddr(pw_k), 6, 0);
    if n > PW_MAX {
        n = PW_MAX;
    }
    return n;
}

// The ring handles mapped shared before their first use (xe_glue.tl's
// startup mappings, beside x4k_pre); the scratch lines and key caches go
// shared there under TL_X3_KW or TL_PW (xe_x4.tl x4k_pre).
fn pw_pre() -> u64 {
    if pw_env() == 0 || x3_hdm_p != 0 {
        return 0;
    }
    x3_hdm_p = nd_mmap_shared(X3_HDB);
    pw_hdm = x3_hdm_p;
    return 0;
}

// 1 while the tables are shared with the helpers (node/propose.tl pr_fork
// then builds in this process).
@total fn pw_live() -> u64 {
    if pw_on == PwOn.On || st_pa_shared() == 1 {
        return 1;
    }
    return 0;
}

@span(return, PW_SHB) fn pw_m() -> u64 {
    if pw_sh == 0 {
        exit(X4_HALT);
    }
    return pw_sh;
}

@pre(o <= 4088) fn pw_rd(o: u64) -> u64 {
    return load64(mem_sl(pw_m(), PW_SHB, o, 8));
}

@pre(o <= 4088) fn pw_wr(o: u64, v: u64) -> u64 {
    store64(mem_sl(pw_m(), PW_SHB, o, 8), v);
    return 0;
}

@pre(w < PW_MAX && o <= 192) fn pw_cw(w: u64, o: u64) -> u64 {
    return mem_sl(pw_m(), PW_SHB, 256 * w + o, 8);
}

// The tables' owner, once between blocks: the tables shared and the
// helpers forked. The helpers forked (0: off, or a shared input missing).
fn pw_start() -> u64 {
    let nw = pw_env();
    if pw_on == PwOn.On || nw == 0 || pw_hdm == 0 || pw_hdm != x3_hdm_p || x3_tsm_p == 0 {
        return 0;
    }
    if st_pa_share() != 1 {
        return 0;
    }
    pw_sh = xo_map(PW_SHB, 0);
    xo_populate(pw_m(), 4096);
    pw_seq = 0;
    let me = xo_getpid();
    let w = 0;
    while w < nw && w < PW_MAX fuel PW_MAX {
        store64(pw_cw(w, PW_C_REQ), 0);
        store64(pw_cw(w, PW_C_DONE), 0);
        flush();
        x4_fork_skip(1);
        let pid = xo_fork();
        if pid == 0 {
            ly_child();
            pw_main(me, w);
            xo_exit(0);
            return 0;
        }
        x4_fork_skip(0);
        if sk_bad(pid) == 1 {
            break;
        }
        pw_pid[w] = pid;
        w = w + 1;
    }
    pw_nw = w;
    pw_on = PwOn.On;
    return w;
}

// Helper w's loop: each post's party w + 1; it dies with its caller.
@pre(w < PW_MAX) fn pw_main(ppid: u64, w: u64) -> u64 {
    xo_pdeath(ppid);
    if xm_base != 0 {
        xm_attach(1 << XM_R_RECS);
    }
    let rq = pw_cw(w, PW_C_REQ);
    let dn = pw_cw(w, PW_C_DONE);
    let last = 0;
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        it = it + 1;
        let q = load64(rq);
        if q == last {
            if it % 64 == 0 {
                xo_wait(rq, q, 100000000);
            }
        } else {
            let np = pw_rd(PW_NP);
            let h0 = pw_rd(PW_H0);
            let h = pw_rd(PW_H);
            // the post's records as x3_rec reads them: a peer block's shared
            // arena, or admission's slab by the post's refs
            x3_vm = pw_rd(PW_VM) & 1;
            if x3_vm == 0 && h0 <= h && h <= PR_MAXTX {
                let i = h0;
                while i < h fuel PR_MAXTX {
                    xe_st32(mem_sl(bufaddr(xpp_refs), XPP_REFB, wmul(i, 4), 4), xe_ld32(mem_sl(pw_m(), PW_SHB, PW_REFS + 4 * i, 4)));
                    i = i + 1;
                }
            }
            if np <= 9 {
                pw_run(w + 1, np);
            }
            store64(dn, q);
            xo_wake(dn, 1);
            last = q;
            it = 0;
        }
    }
    return 0;
}

// The party of record s among np.
@total fn pw_part(s: u64, np: u64) -> u64 {
    if np == 0 {
        return 0;
    }
    return (s / 152) % np;
}

// Party q's handed-back write e (its k-th).
@pre(q < 9) fn pw_fbput(q: u64, k: u64, e: u64) -> u64 {
    if k >= PW_FBN {
        return 0;
    }
    store64(mem_sl(pw_m(), PW_SHB, PW_FB + PW_FBQ * q + 8 * k, 8), e);
    return 0;
}

// Party q of np over positions h0 .. h (the post's words in pw_m): its
// records written, its answer at PW_R + 64 q. Run by the caller (q 0, and a dead
// helper's party) and by the helpers.
@pre(q < 9 && np <= 9) fn pw_run(q: u64, np: u64) -> u64 {
    let sh = pw_m();
    let h0 = pw_rd(PW_H0);
    let h = pw_rd(PW_H);
    let j0 = pw_rd(PW_J0);
    let d0 = pw_rd(PW_D0);
    let sn = pw_rd(PW_SN);
    let jep = pw_rd(PW_JEP);
    let a = pw_rd(PW_A);
    let stg = pw_rd(PW_STG);
    let r0 = PW_R + 64 * q;
    let c = 0;
    while c < 9 fuel 9 {
        pw_cnt[c] = 0;
        c = c + 1;
    }
    let n = 0;
    let nfb = 0;
    if h0 < h && h <= PR_MAXTX && np > 0 {
        let i = h0;
        while i < h fuel PR_MAXTX {
            let x = x3_tsp(i);
            if load64(x + X3_TFL) == 1 {
                let p = load64(x + X3_TPOS);
                if p < XE_RN {
                    let hd = x3_hdl(p);
                    let k = 0;
                    while k < 2 fuel 2 {
                        let s = load64(hd + 8);
                        if k == 1 {
                            s = load64(hd);
                        }
                        if s == 0 {
                            if q == 0 {
                                pw_fbput(0, nfb, wadd(wmul(i, 2), k));
                                nfb = wadd(nfb, 1);
                            }
                        } else {
                            let pt = pw_part(s, np);
                            if pt < 9 {
                                pw_cnt[pt] = wadd(pw_cnt[pt], 1);
                            }
                            if pt == q && n < 65536 {
                                pw_s[n] = s;
                                pw_i[n] = wadd(wmul(i, 2), k);
                                n = n + 1;
                            }
                        }
                        k = k + 1;
                    }
                }
            }
            i = i + 1;
        }
    }
    let pre = 0;
    let c2 = 0;
    while c2 < q && c2 < 9 fuel 9 {
        pre = wadd(pre, pw_cnt[c2]);
        c2 = c2 + 1;
    }
    let jo = wadd(j0, pre);
    let dofs = wadd(d0, pre);
    let uj = 0;
    let ud = 0;
    let e = 0;
    while e < n && e < 65536 fuel 65536 {
        let f = wadd(e, PW_PF);
        if f < n && f < 65536 {
            let sf = pw_s[f];
            prefetch(sf);
            prefetch(wadd(sf, 64));
            prefetch(wadd(sf, 128));
        }
        let s2 = pw_s[e];
        let pi = pw_i[e];
        let i2 = pi >> 1;
        let r = 0;
        let sm = 0;
        let so = wadd(pre, ud);
        if stg != 0 && so < 65536 {
            sm = stg;
        } else {
            so = 0;
        }
        let sg = mem_sl(sh, PW_SHB, PW_ST + 80 * so, 80);
        if i2 < PR_MAXTX {
            let x2 = x3_tsp(i2);
            if (pi & 1) == 0 {
                r = st_pa_put(s2, a, x2 + X3_TOK, bufaddr(pw_z), wadd(jo, uj), jep, sn, sg, sm);
            } else {
                r = st_pa_put(s2, a, x2 + X3_TRK, x3_rec(i2) + XR_REPLAY, wadd(jo, uj), jep, sn, sg, sm);
            }
        }
        if r == 0 {
            pw_fbput(q, nfb, pi);
            nfb = wadd(nfb, 1);
        } else {
            uj = wadd(uj, 1);
            if r == 2 {
                st_pa_dput(wadd(dofs, ud), s2);
                ud = wadd(ud, 1);
            } else if r == 3 {
                ud = wadd(ud, 1);
            }
        }
        e = e + 1;
    }
    pw_wr(r0, uj);
    pw_wr(r0 + 8, ud);
    pw_wr(r0 + 16, nfb);
    return 0;
}

// Helper w's answer to post q; its death halts the caller (the records it
// wrote and their journal entries are not known).
@pre(w < PW_MAX) fn pw_wait(w: u64, q: u64) -> u64 {
    let dn = pw_cw(w, PW_C_DONE);
    let it = 0;
    while it < 18446744073709551615 fuel 18446744073709551615 {
        if load64(dn) == q {
            return 1;
        }
        if it > PW_SPIN {
            xo_wait(dn, load64(dn), 2000000);
            if it % 64 == 0 && xo_wait4(pw_pid[w], 1, RT_CH_XE_X4) == pw_pid[w] {
                exit(X4_HALT);
            }
        }
        it = it + 1;
    }
    return 0;
}

// x3_put_nonce_at's writes of existing records over h0 .. h (nm the
// NonceManager's address) posted to the parties: 0, or XE_U64 when not
// posted (the caller writes them itself; pw_join then returns XE_U64).
@span(nm, 20) fn pw_post(h0: u64, h: u64, nm: u64) -> u64 {
    pw_pst = PwPost.Idle;
    let nw = pw_nw;
    if pw_on != PwOn.On || nw == 0 || nw > PW_MAX {
        pw_why = (pw_why & 0xFFFFFFF0) | 1;
        return XE_U64;
    }
    if h > PR_MAXTX || h0 >= h || h - h0 < PW_MIN {
        pw_why = (pw_why & 0xFFFFFFF0) | 3;
        return XE_U64;
    }
    let a = xn_sha(nm);
    if a == 0 {
        pw_why = (pw_why & 0xFFFFFFF0) | 4;
        return XE_U64;
    }
    if st_pa_room(wmul(2, h - h0)) == 0 {
        pw_why = (pw_why & 0xFFFFFFF0) | 5;
        return XE_U64;
    }
    pw_why = pw_why & 0xFFFFFFF0;
    pw_p_t0 = imp_now_us();
    let np = nw + 1;
    let sh = pw_m();
    let i = h0;
    while i < h fuel PR_MAXTX {
        xe_st32(mem_sl(sh, PW_SHB, PW_REFS + 4 * i, 4), x3_ref(i));
        i = i + 1;
    }
    let j0 = st_pa_jn();
    let d0 = st_pa_dsn();
    let stg = sr3_pa_ok(wmul(2, h - h0));
    if stg == 1 && sr3_pa_pend(wmul(2, h - h0)) == 0 {
        stg = 2;
    }
    pw_wr(PW_STG, stg);
    if stg != 0 {
        pw_n_stg = wadd(pw_n_stg, 1);
    }
    pw_wr(PW_H0, h0);
    pw_wr(PW_H, h);
    pw_wr(PW_J0, j0);
    pw_wr(PW_D0, d0);
    pw_wr(PW_SN, st_pa_sn());
    pw_wr(PW_JEP, st_pa_jep());
    pw_wr(PW_A, a);
    pw_wr(PW_NP, np);
    pw_wr(PW_VM, x3_vm);
    pw_seq = wadd(pw_seq, 1);
    let q = pw_seq;
    let w = 0;
    while w < nw && w < PW_MAX fuel PW_MAX {
        if pw_pid[w] != 0 {
            store64(pw_cw(w, PW_C_REQ), q);
            xo_wake(pw_cw(w, PW_C_REQ), 1);
        }
        w = w + 1;
    }
    std_bytes_cp20(bufaddr(pw_pnm), nm);
    pw_pst = PwPost.Posted;
    return 0;
}

// The posted segment's parties joined: party 0 run here, every helper's
// answer waited for, the journal and dirty list closed, the staging streamed
// to r3 and the handed-back records written: the records written (each
// once), or XE_U64 when nothing was posted.
fn pw_join() -> u64 {
    if pw_pst != PwPost.Posted {
        return XE_U64;
    }
    pw_pst = PwPost.Idle;
    let nm = bufaddr(pw_pnm);
    let sh = pw_m();
    let nw = pw_nw;
    let np = pw_rd(PW_NP);
    let q = pw_seq;
    let h0 = pw_rd(PW_H0);
    let h = pw_rd(PW_H);
    let j0 = pw_rd(PW_J0);
    let d0 = pw_rd(PW_D0);
    let a = pw_rd(PW_A);
    let stg = pw_rd(PW_STG);
    if np > 9 || nw > PW_MAX || h > PR_MAXTX {
        return XE_U64;              // (never: pw_post wrote them)
    }
    pw_run(0, np);
    let t1 = imp_now_us();
    let w2 = 0;
    while w2 < nw && w2 < PW_MAX fuel PW_MAX {
        if pw_pid[w2] == 0 {
            pw_run(w2 + 1, np);       // a helper dead before the post: its party here
        } else {
            pw_wait(w2, q);
        }
        w2 = w2 + 1;
    }
    pw_n_wus = wadd(pw_n_wus, wsub(imp_now_us(), t1));
    // the journal's and the dirty list's gaps closed (a party's handed-back
    // writes left its range short), in party order; the counts are party
    // 0's walk's (every party's walk counts the same records)
    let aj = j0;
    let ad = d0;
    let pre = 0;
    let all = 0;
    let fb = 0;
    let p = 0;
    while p < np && p < 9 fuel 9 {
        let r0 = PW_R + 64 * p;
        let uj = pw_rd(r0);
        let ud = pw_rd(r0 + 8);
        let nf = pw_rd(r0 + 16);
        if stg != 0 {
            st_pa_move(aj, wadd(j0, pre), uj, 0, 0, 0);
            pw_stream(a, pre, ud);
        } else {
            st_pa_move(aj, wadd(j0, pre), uj, ad, wadd(d0, pre), ud);
            ad = wadd(ad, ud);
        }
        aj = wadd(aj, uj);
        pre = wadd(pre, pw_cnt[p]);
        all = wadd(all, uj);
        if nf > PW_FBN {
            fb = 1;
        }
        p = p + 1;
    }
    st_pa_close(aj, ad);
    if stg != 0 {
        sr3_pa_end();
    }
    // the handed-back writes, the usual way: the evicted seen entries
    // first, then the ring slots (the sequential pass's order)
    let z = x3_s(X3_SK);
    hd_zero(z, 32);
    let kind = 0;
    while kind < 2 fuel 2 {
        let p2 = 0;
        while p2 < np && p2 < 9 fuel 9 {
            let nf2 = pw_rd(PW_R + 64 * p2 + 16);
            if nf2 > PW_FBN {
                nf2 = PW_FBN;
            }
            let k = 0;
            while k < nf2 fuel PW_FBN {
                let e = load64(mem_sl(sh, PW_SHB, PW_FB + PW_FBQ * p2 + 8 * k, 8));
                let i2 = e >> 1;
                if (e & 1) == kind && i2 < PR_MAXTX {
                    pw_back(i2, kind, nm, z);
                    pw_n_fb = wadd(pw_n_fb, 1);
                }
                k = k + 1;
            }
            p2 = p2 + 1;
        }
        kind = kind + 1;
    }
    if fb != 0 {
        // a party's list overflowed (never at today's sizes): every
        // existing record written again the usual way (the written ones
        // take the same value again: no journal entry, no new dirty mark)
        let kind2 = 0;
        while kind2 < 2 fuel 2 {
            let i3 = h0;
            while i3 < h fuel PR_MAXTX {
                if load64(x3_tsp(i3) + X3_TFL) == 1 {
                    pw_back(i3, kind2, nm, z);
                }
                i3 = i3 + 1;
            }
            kind2 = kind2 + 1;
        }
    }
    pw_n_job = wadd(pw_n_job, 1);
    pw_n_us = wadd(pw_n_us, wsub(imp_now_us(), pw_p_t0));
    return all;
}

// The caller: a party's n staged records from staging entry k0 on to r3 (owner
// account record a's).
fn pw_stream(a: u64, k0: u64, n: u64) -> u64 {
    let sh = pw_m();
    let hk = st_pa_hkey(a);
    let k = 0;
    while k < n && k < 65536 fuel 65536 {
        let so = wadd(k0, k);
        if so < 65536 {
            let e = mem_sl(sh, PW_SHB, PW_ST + 80 * so, 80);
            let f = wadd(so, 8);
            if f < 65536 && wadd(k, 8) < n {
                prefetch(mem_sl(sh, PW_SHB, PW_ST + 80 * f, 80));
            }
            sr3_pa_slot(hk, e + 16, e + 48, load64(e), load64(e + 8));
        }
        k = k + 1;
    }
    return 0;
}

// A handed-back write of position i (kind 0 its evicted hash's seen entry
// zeroed, 1 its ring slot's new hash), as x3_put_nonce_at writes it.
@span(nm, 20, z, 32) @pre(i < PR_MAXTX) fn pw_back(i: u64, kind: u64, nm: u64, z: u64) -> u64 {
    let x = x3_tsp(i);
    let p = load64(x + X3_TPOS);
    if p >= XE_RN || load64(x + X3_TFL) != 1 {
        return 0;
    }
    let hd = x3_hdl(p);
    if kind == 0 {
        if xn_wr(nm, x + X3_TOK, load64(hd + 8), z) == 0 {
            rt_fatal(99);
        }
        return 0;
    }
    let wr = xn_ring_wr(p, nm, x + X3_TRK, load64(hd), x3_rec(i) + XR_REPLAY);
    if wr == 0 {
        rt_fatal(99);
        return 0;
    }
    store64(hd, wr);
    return 0;
}
