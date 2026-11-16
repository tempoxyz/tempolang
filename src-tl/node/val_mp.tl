// node_val_mp: multi-proposer lanes (TL_MP), split from node/val_glue.tl
// while that file is checked and this one is not yet: val_glue calls in
// through its vgl_mp_* wrappers. Joined after val_glue.tl
// (scripts/node-devnet/build-validator.sh).

// Height of the block with digest d: node/val_glue.tl vg_height's,
// copied to this @legacy file (a checked function with requirements on d
// can't be called from unchecked code).
fn vgm_height(d: u64) -> u64 {
    let s = vt_find(d);
    if s < VT_N {
        return vt_num[s];
    }
    if vt_have_tip == 1 && mem_eq(d, vt_tip, 32) == 1 {
        return vt_tip_num;
    }
    let e = sb_find(d);
    if e < VD_NB && sb_num[e] != U64_ALL {
        return sb_num[e];
    }
    return U64_ALL;
}

// The transactions partition q's sub-block carries (0: none came).
fn vg_sb_count(q: u64) -> u64 {
    if vg_sb_len[q] == 0 {
        return 0;
    }
    return load64(vg_sb_buf + q * VG_SB_CAP + 58);
}

// Multi-proposer lanes (TL_MP=<ms>, tl-only; docs/ARCHITECTURE.md
// "Multi-proposer lanes"). Every validator builds its own partition's
// lane (the senders whose address's last 8 bytes mod vd_n is its index,
// as a sub-block: selected, executed in build mode and recorded) on the
// newest block it verified or proposed, and sends it to every peer; no
// leader asks for it. Once it holds all vd_n lanes of a round (or
// TL_MP ms passed: a missing lane is empty), it seals the union itself
// (vg_sb_seal: the lanes in the view's rotation, replayed from their
// records, no deadline, no transactions of its own) with the header every
// validator derives alike: the lanes' f+1-th smallest timestamp (each
// lane carries its builder's clock), zero beneficiary, no extra data, and
// the consensus context of the view's leader (sx_leader). The leader proposes that digest without building
// (vg_mp_prop), and every validator whose union matched finds it already
// verified (VT_VALID): the leader's round trip and its serial seal are
// gone. A validator whose union differs (a lane it missed, a pool that
// refused a transaction) verifies the leader's block as any other: the
// lanes are an optimization under Simplex, never a source of agreement.
const VG_MP_H = 4;               // sealed unions node_propose can take
var vg_mp_on: u64;
var vg_mp_gen: u64;              // the round's union marks (vg_sb_v)
var vg_mp_act: u64;              // 1: a round is open
var vg_mp_cv: u64;               // its view (the union's)
var vg_mp_ep: u64;               // its epoch
var vg_mp_sealed: u64;           // 1: its union sealed or given up
var vg_mp_kpend: u64;            // a round to open at the next idle step
var vg_mp_kpar: [u8; 32];
var vg_mp_kcv: u64;
var vg_mp_kep: u64;
var vg_mp_pb: u64;               // VG_SB_NMAX * VG_SB_CAP: lanes ahead of their round
var vg_mp_pl: [u64; VG_SB_NMAX];
var vg_mp_fee: [u8; 32];         // the unions' beneficiary: zero
var vg_mp_hd: [u8; 128];         // VG_MP_H sealed digests,
var vg_mp_hp: [u8; 128];         // their parents,
var vg_mp_hv: [u64; VG_MP_H];    // views,
var vg_mp_he: [u64; VG_MP_H];    // epochs
var vg_mp_hn: [u64; VG_MP_H];    // and transactions
var vg_mp_hs: [u64; VG_MP_H];    // 1: the leader builds instead (lanes missing)
var vg_mp_rv: u64;               // the last round vg_mp_start refused: view
var vg_mp_rp: [u8; 32];          // and parent
var vg_mp_hi: u64;
var vg_mp_sv: u64;               // the last view vg_mp_seen counted
var vg_mp_pms: u64;              // the open round's parent's timestamp (ms)
var vg_mp_vv: u64;               // the newest view we verified or proposed
var vg_n_mp_spec: u64;           // rounds opened on our own union, before its vote
var vg_mp_ts: [u64; VG_SB_NMAX]; // its lanes' timestamps, sorted at the seal
var vg_mp_dig: [u8; 32];
var vg_mp_k1: [u8; 8] = "TL_MP=";
var vg_n_mp_round: u64;          // rounds opened (our lane built and sent)
var vg_n_mp_ltx: u64;            // our lanes' transactions
var vg_n_mp_lms: u64;            // their build time (ms)
var vg_n_mp_in: u64;             // peers' lanes taken into an open round
var vg_n_mp_early: u64;          // of them, ones that came before the round
var vg_n_mp_seal: u64;           // unions sealed
var vg_n_mp_stx: u64;            // their transactions
var vg_n_mp_sms: u64;            // their seal time (ms)
var vg_n_mp_wait: u64;           // sealed at TL_MP's end, short of a lane
var vg_n_mp_hit: u64;            // blocks to verify that were our union
var vg_n_mp_miss: u64;           // ones of a view we sealed, another digest
var vg_n_mp_prop: u64;           // proposals of our sealed union
var vg_n_mp_fall: u64;           // proposals built the usual way instead
var vg_m_mpl: [u8; 104] = " mp round/ltx/lms/in/early/seal/stx/sms/wait/hit/miss/prop/fall/spec/sl/slost/oms ";

// The round of view cv on par (a block we verified or proposed), opened at
// the next idle step: a later view replaces a pending or open round, and
// so does another parent for the same view (a leader's block that was not
// our union).
fn vg_mp_kick(par: u64, cv: u64, ep: u64) -> u64 {
    if vg_mp_on == 0 {
        return 0;
    }
    if cv > vg_mp_vv + 1 && cv <= vg_mp_vv + 1000000 {
        vg_mp_vv = cv - 1;
    }
    if vg_mp_act == 1 && (cv < vg_mp_cv || (cv == vg_mp_cv && mem_eq(par, bufaddr(vg_sb_par), 32) == 1)) {
        return 0;
    }
    if vg_mp_kpend == 1 && cv < vg_mp_kcv {
        return 0;
    }
    mem_copy(bufaddr(vg_mp_kpar), par, 32);
    vg_mp_kcv = cv;
    vg_mp_kep = ep;
    vg_mp_kpend = 1;
    return 1;
}

// Opens the pending round: the request every validator derives alike,
// the lanes that came ahead of it, and our own lane built and sent.
fn vg_mp_start() -> u64 {
    let sp = vg_ml_poll(bufaddr(vg_mp_kpar), vg_mp_kcv);
    if sp == 1 {
        return 0;                    // its lane is still building: the next idle step looks again
    }
    vg_mp_kpend = 0;
    let par = bufaddr(vg_mp_kpar);
    let cv = vg_mp_kcv;
    let pms = vgm_sb_pms(par);
    vg_mp_rv = cv;
    mem_copy(bufaddr(vg_mp_rp), par, 32);
    if pms == U64_ALL || cv == 0 || vd_n < 2 || vd_n > VG_SB_NMAX || vd_me >= vd_n || pr_ready == 0 || mp_fd == 0 {
        return 0;
    }
    if ep_len != 0 {
        // not near an epoch's boundary (outcome, dealer logs, re-proposal)
        let ph = vgm_height(par);
        if ph == U64_ALL || ph + 2 >= ep_last(vg_mp_kep) || vgm_can_log(vg_mp_kep, ph + 1) == 1 {
            vg_mp_act = 0;
            return 0;
        }
    }
    vg_mp_rv = 0;
    vg_mp_gen = vg_mp_gen + 1;
    vg_sb_v = vg_mp_gen;
    vg_mp_act = 1;
    vg_mp_sealed = 0;
    vg_mp_cv = cv;
    vg_mp_ep = vg_mp_kep;
    mem_copy(bufaddr(vg_sb_par), par, 32);
    vg_sb_np = vd_n;
    vg_sb_got = 0;
    vg_mp_pms = pms;
    vg_sb_t0 = sk_now_ms();
    // our lane's timestamp: our clock (the union takes the lanes' f+1-th
    // smallest, vg_mp_tick)
    vg_sb_ts = vg_sb_t0;
    if sp == 2 {
        vg_sb_ts = load64(vg_ml + 24);
        if vg_sb_ts <= pms {
            sp = 0;
            vg_n_mp_slost = vg_n_mp_slost + 1;
        }
    }
    if vg_sb_ts <= pms {
        vg_sb_ts = pms + 1;
    }
    let b = vg_sb_rq;
    store8(b, VG_SB_REQ);
    store8(b + 1, 1);
    store64(b + 2, vg_mp_ep);
    store64(b + 10, cv);
    store64(b + 18, cv - 1);
    store64(b + 26, vg_sb_ts);
    mem_copy(b + 34, par, 32);
    mem_copy(b + 66, bufaddr(vg_mp_fee), 32);
    mem_copy(b + 98, bufaddr(vg_mp_fee), 20);
    store64(b + 118, 0);
    store64(b + 126, vd_n);
    vg_sb_rqn = 134;
    vg_sb_rqhave = 0;
    let q = 0;
    while q < VG_SB_NMAX fuel VG_SB_NMAX {
        vg_sb_len[q] = 0;
        let pn = vg_mp_pl[q];
        if pn != 0 {
            let pb = vg_mp_pb + q * VG_SB_CAP;
            if q != vd_me && q < vd_n && load64(pb + 10) == cv && mem_eq(pb + 18, par, 32) == 1 {
                mem_copy(vg_sb_buf + q * VG_SB_CAP, pb, pn);
                vg_sb_len[q] = pn;
                vg_sb_got = vg_sb_got + 1;
                vg_n_mp_in = vg_n_mp_in + 1;
                vg_n_mp_early = vg_n_mp_early + 1;
                vg_mp_pl[q] = 0;
            } else if load64(pb + 10) <= cv {
                vg_mp_pl[q] = 0;
            }
        }
        q = q + 1;
    }
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    let fr = vt_fee_recipient;
    vt_fee_recipient = b + 98;
    vt_ctx_epoch = vg_mp_ep;
    vt_ctx_pview = cv - 1;
    vt_ctx_on = 0;
    let o = vg_sb_buf + vd_me * VG_SB_CAP;
    let t0 = sk_now_ms();
    let n = 0;
    if sp == 2 {
        // the lane the sealer child built on our own lane's state
        // (vg_ml_child): the union's digest is its parent
        n = load64(vg_ml + 16);
        mem_copy(o, vg_ml + VG_ML_HDR, n);
        mem_copy(o + 18, par, 32);
        t0 = t0 - load64(vg_ml + 32);
        vg_n_mp_oms = vg_n_mp_oms + load64(vg_ml + 48);
        vg_n_mp_sl = vg_n_mp_sl + 1;
        vg_ml_reap();
    } else {
        vg_ml_reap();
        n = vgm_sb_build(o);
        if n == 0 {
            pr_nsel = 0;
            n = vgm_sb_write(b, o, 0);
        }
    }
    vt_fee_recipient = fr;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    store64(o + 66, vg_sb_ts);
    vg_sb_len[vd_me] = n;
    vg_n_mp_lms = vg_n_mp_lms + sk_now_ms() - t0;
    vg_n_mp_ltx = vg_n_mp_ltx + load64(o + 58);
    vg_n_mp_round = vg_n_mp_round + 1;
    vg_gb_flush();
    np_bcast(6, 0, o, n);
    return 1;
}

// A peer's lane: into the open round, or kept for a round ahead of it.
fn vg_mp_lane_in(p: u64, n: u64) -> u64 {
    if n < VG_SB_HDR || n > VG_SB_CAP || vgm_sb_ok(p, n) == 0 {
        return 0;
    }
    let part = load64(p + 50);
    if part >= VG_SB_NMAX || part == vd_me {
        return 0;
    }
    let cv = load64(p + 10);
    if vg_mp_act == 1 && vg_mp_sealed == 0 && cv == vg_mp_cv && part < vg_sb_np && mem_eq(p + 18, bufaddr(vg_sb_par), 32) == 1 {
        if vg_sb_len[part] == 0 {
            mem_copy(vg_sb_buf + part * VG_SB_CAP, p, n);
            vg_sb_len[part] = n;
            vg_sb_got = vg_sb_got + 1;
            vg_n_mp_in = vg_n_mp_in + 1;
        }
        return 0;
    }
    if vg_mp_act == 0 || cv >= vg_mp_cv {
        mem_copy(vg_mp_pb + part * VG_SB_CAP, p, n);
        vg_mp_pl[part] = n;
    }
    return 0;
}

// The idle step: open a pending round, or seal the open one's union once
// every lane is in (or TL_MP ms passed) and its view's leader is known.
fn vg_mp_tick() -> u64 {
    if vg_sb_cfgd == 0 {
        vg_sb_cfg();
    }
    if vg_mp_on == 0 {
        return 0;
    }
    if vg_mp_kpend == 1 {
        return vg_mp_start();
    }
    if vg_mp_act == 0 || vg_mp_sealed == 1 {
        return 0;
    }
    let have = 0;
    let q = 0;
    while q < vg_sb_np fuel VG_SB_NMAX {
        if vg_sb_len[q] != 0 {
            have = have + 1;
        }
        q = q + 1;
    }
    let now = sk_now_ms();
    if have < vg_sb_np && now < vg_sb_t0 + vg_sb_ms {
        return 0;
    }
    let l = sx_leader(vg_mp_cv);
    if l == SX_NOLEADER || l >= SX_NMAX {
        if now > vg_sb_t0 + 4 * vg_sb_ms {
            vg_mp_sealed = 1;
        }
        return 0;
    }
    // the union's timestamp: the f+1-th smallest of the lanes' (at most f
    // faulty lanes can't move it past every honest clock), after the parent's
    let nt = 0;
    q = 0;
    while q < vg_sb_np fuel VG_SB_NMAX {
        if vg_sb_len[q] != 0 {
            let t = load64(vg_sb_buf + q * VG_SB_CAP + 66);
            let j = nt;
            while j > 0 && vg_mp_ts[j - 1] > t fuel VG_SB_NMAX {
                vg_mp_ts[j] = vg_mp_ts[j - 1];
                j = j - 1;
            }
            vg_mp_ts[j] = t;
            nt = nt + 1;
        }
        q = q + 1;
    }
    let fq = (vg_sb_np - 1) / 3;
    if fq >= nt {
        fq = nt - 1;
    }
    vg_sb_ts = vg_mp_ts[fq];
    if vg_sb_ts <= vg_mp_pms {
        vg_sb_ts = vg_mp_pms + 1;
    }
    // a missing lane is empty; the leader builds a full block instead
    // (every partition) when fewer than 2f+1 lanes came, or on every 4th
    // view, so an absent validator's partition still lands
    let short = 0;
    if have < vg_sb_np {
        vg_n_mp_wait = vg_n_mp_wait + 1;
        if have < vg_sb_np - fq || vg_mp_cv % 4 == 0 {
            short = 1;
        }
    }
    vg_mp_sealed = 1;
    let co = vt_ctx_on;
    let ce = vt_ctx_epoch;
    let cp = vt_ctx_pview;
    let fr = vt_fee_recipient;
    let bm = vt_build_ms;
    vt_fee_recipient = bufaddr(vg_mp_fee);
    vt_ctx_epoch = vg_mp_ep;
    vt_ctx_pview = vg_mp_cv - 1;
    sx_participant_pk(l, vt_ctx_leader);
    vt_extra_n = 0;
    vt_build_ms = 0;
    vt_ctx_on = 0;
    if short == 0 && vg_mp_cv <= vg_mp_vv + 1 {
        vg_ml_fork();
    }
    let t0 = sk_now_ms();
    let r = vgm_sb_seal(bufaddr(vg_sb_par), vg_mp_cv, bufaddr(vg_mp_dig));
    if r == 1 && vg_ml_pid != 0 {
        mem_copy(bufaddr(vg_ml_dig), bufaddr(vg_mp_dig), 32);
    }
    let k = pr_nsel;
    vt_fee_recipient = fr;
    vt_build_ms = bm;
    vt_ctx_on = co;
    vt_ctx_epoch = ce;
    vt_ctx_pview = cp;
    if r != 1 {
        return 0;
    }
    let h = vg_mp_hi % VG_MP_H;
    vg_mp_hi = vg_mp_hi + 1;
    mem_copy(bufaddr(vg_mp_hd) + 32 * h, bufaddr(vg_mp_dig), 32);
    mem_copy(bufaddr(vg_mp_hp) + 32 * h, bufaddr(vg_sb_par), 32);
    vg_mp_hv[h] = vg_mp_cv;
    vg_mp_he[h] = vg_mp_ep;
    vg_mp_hn[h] = k;
    vg_mp_hs[h] = short;
    // the next round on this union at once: its lanes are built while the
    // union's view is voted on (at most two views past the newest block
    // we verified or proposed; a leader's other block replaces the round)
    if short == 0 && vg_mp_cv <= vg_mp_vv + 1 {
        let vv = vg_mp_vv;
        vg_mp_kick(bufaddr(vg_mp_dig), vg_mp_cv + 1, vg_mp_ep);
        vg_mp_vv = vv;
        vg_n_mp_spec = vg_n_mp_spec + 1;
    }
    vg_n_mp_seal = vg_n_mp_seal + 1;
    vg_n_mp_stx = vg_n_mp_stx + k;
    vg_n_mp_sms = vg_n_mp_sms + sk_now_ms() - t0;
    return 1;
}

// The next lane beside the seal (TL_MP_SPEC, default 1 under TL_MP): the
// round's lane for view v + 1 builds on the union of view v, so it waited
// for that union's seal (a replay of every lane) on the validator's one
// thread. At the seal, vg_ml_fork forks a child that seals the union of our
// own lane alone (its records replayed: a quarter of the seal's work under
// four validators) and builds our next lane on that state, while the
// validator seals the full union and keeps voting; the next round takes
// the child's lane (its parent field set to the union's digest) instead of
// building. Our lane's senders are our partition's alone, so the other
// lanes' writes it missed are those a union replays across lanes anyway:
// a record whose reads they changed is refused and its transaction runs
// (imp_sb_commit), and a transaction the union refused leaves the next
// lane's later nonces to fail there, so the union stays what every
// validator derives from the lanes. The child uses the warm workers
// (vpx_wm_busy holds the verifier's hand-offs meanwhile). Mapping: 0
// generation, 8 state (1 building, 2 done, 3 failed), 16 lane bytes, 24
// its timestamp, 32 its build ms, 40 its view, 48 the own union's ms, 56
// its transactions, 64 the own union's digest; the lane at VG_ML_HDR.
const VG_ML_HDR = 4096;
var vg_ml_on: u64;
var vg_ml_k: [u8; 16] = "TL_MP_SPEC=";
var vg_ml: u64;                  // the shared mapping, 0 none
var vg_ml_pid: u64;
var vg_ml_gen: u64;
var vg_ml_cv: u64;               // the child's lane's view
var vg_ml_t0: u64;
var vg_ml_dig: [u8; 32];         // the union its lane goes on, once sealed
var vg_n_mp_sl: u64;             // lanes the child built that a round took
var vg_n_mp_slost: u64;          // children reaped without their lane taken
var vg_n_mp_oms: u64;            // the children's own-union ms

fn vg_ml_reap() -> u64 {
    vpx_wm_oth = 0;
    if vg_ml_pid != 0 {
        imp_wm_done1();
        syscall6(62, vg_ml_pid, 9, 0, 0, 0, 0);
        syscall6(61, vg_ml_pid, 0, 0, 0, 0, 0);
        vg_ml_pid = 0;
    }
    return 0;
}

// The child of the round being sealed (the glue set its consensus
// context and vg_sb_ts, the union's timestamp): our own lane's union, then
// our next lane on it.
fn vg_ml_child() -> u64 {
    if imp_wm_box != 0 && imp_px_pool == 1 {
        imp_px_pub = 0;
    } else {
        imp_px_own();
    }
    ovl_mirror(0, 0, 0, 0, 0);
    rcw_ro = 1;
    let h = vg_ml;
    let st = 3;
    let q = 0;
    while q < VG_SB_NMAX fuel VG_SB_NMAX {
        if q != vd_me {
            vg_sb_len[q] = 0;
        }
        q = q + 1;
    }
    let uts = vg_sb_ts;
    let d = h + 64;
    let t0 = sk_now_ms();
    let r = vgm_sb_seal(bufaddr(vg_sb_par), vg_mp_cv, d);
    store64(h + 48, sk_now_ms() - t0);
    if r == 1 {
        let cv = vg_mp_cv + 1;
        let ts = sk_now_ms();
        if ts <= uts {
            ts = uts + 1;
        }
        let b = vg_sb_rq;
        store8(b, VG_SB_REQ);
        store8(b + 1, 1);
        store64(b + 2, vg_mp_ep);
        store64(b + 10, cv);
        store64(b + 18, cv - 1);
        store64(b + 26, ts);
        mem_copy(b + 34, d, 32);
        mem_copy(b + 66, bufaddr(vg_mp_fee), 32);
        mem_copy(b + 98, bufaddr(vg_mp_fee), 20);
        store64(b + 118, 0);
        store64(b + 126, vd_n);
        vt_fee_recipient = b + 98;
        vt_ctx_epoch = vg_mp_ep;
        vt_ctx_pview = cv - 1;
        vt_ctx_on = 0;
        let o = h + VG_ML_HDR;
        let t1 = sk_now_ms();
        let n = vgm_sb_build(o);
        if n == 0 {
            pr_nsel = 0;
            n = vgm_sb_write(b, o, 0);
        }
        store64(o + 66, ts);
        store64(h + 16, n);
        store64(h + 24, ts);
        store64(h + 32, sk_now_ms() - t1);
        store64(h + 56, load64(o + 58));
        st = 2;
    }
    store64(h + 8, st);
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Starts the child for the round being sealed: 1 started.
fn vg_ml_fork() -> u64 {
    vg_ml_reap();
    if vg_ml_on == 0 || ovl_on() == 0 || vt_self_check != 0 {
        return 0;
    }
    if vg_ml == 0 {
        let m = syscall6(9, 0, VG_ML_HDR + VG_SB_CAP, 3, 0x21, 18446744073709551615, 0);
        if m > 18446744073709547520 {
            return 0;
        }
        vg_ml = m;
    }
    let h = vg_ml;
    vg_ml_gen = vg_ml_gen + 1;
    store64(h, vg_ml_gen);
    store64(h + 8, 1);
    store64(h + 40, vg_mp_cv + 1);
    vg_ml_cv = vg_mp_cv + 1;
    store64(bufaddr(vg_ml_dig), 0);
    store64(bufaddr(vg_ml_dig) + 8, 0);
    store64(bufaddr(vg_ml_dig) + 16, 0);
    store64(bufaddr(vg_ml_dig) + 24, 0);
    vg_ml_t0 = sk_now_ms();
    let pp = syscall6(39, 0, 0, 0, 0, 0, 0);
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        imp_pdeath(pp);
        vg_ml_child();
    }
    if pid > 18446744073709547520 {
        return 0;
    }
    if imp_wm_box != 0 {
        imp_px_pub = 0;
        vpx_wm_oth = h + 8;          // the verifier holds its hand-offs while the child builds
    }
    vg_ml_pid = pid;
    return 1;
}

// The child's lane for a round opening on par at view cv: 2 ready, 1
// still building (within twice the lane's budget past its start), else 0
// (none, another round's, failed or late: reaped).
fn vg_ml_poll(par: u64, cv: u64) -> u64 {
    if vg_ml_pid == 0 {
        return 0;
    }
    let st = load64(vg_ml + 8);
    if load64(vg_ml) == vg_ml_gen && cv == vg_ml_cv && mem_eq(par, bufaddr(vg_ml_dig), 32) == 1 {
        if st == 2 {
            return 2;
        }
        if st == 1 && sk_now_ms() < vg_ml_t0 + 2 * vg_sb_ms + 100 {
            return 1;
        }
    }
    vg_ml_reap();
    vg_n_mp_slost = vg_n_mp_slost + 1;
    return 0;
}

// node_propose under TL_MP: 1 our sealed union for (parent, view) at out,
// 0 not yet (the voter asks again), 2 build the usual way.
fn vg_mp_prop(parent: u64, view: u64, out: u64) -> u64 {
    if view != sx_hook_parent_view + 1 {
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    let k = 0;
    while k < VG_MP_H fuel VG_MP_H {
        if vg_mp_hv[k] == view && vg_mp_he[k] == sx_hook_epoch && mem_eq(bufaddr(vg_mp_hp) + 32 * k, parent, 32) == 1 {
            let d = bufaddr(vg_mp_hd) + 32 * k;
            let s = vt_find(d);
            if vg_mp_hs[k] == 1 {
                // lanes missing: a full block of our own, every partition
                vg_n_mp_fall = vg_n_mp_fall + 1;
                return 2;
            }
            if s != VT_NONE && vt_st[s] == VT_VALID {
                mem_copy(out, d, 32);
                pr_nsel = vg_mp_hn[k];
                pr_ms = 0;
                pr_ms_sel = 0;
                pr_ms_exec = 0;
                pr_selcap = 0;
                pr_pre = 3;
                vg_n_mp_prop = vg_n_mp_prop + 1;
                return 1;
            }
        }
        k = k + 1;
    }
    if vg_mp_act == 1 && vg_mp_cv == view && mem_eq(parent, bufaddr(vg_sb_par), 32) == 1 {
        if vg_mp_sealed == 0 && sk_now_ms() < vg_sb_t0 + 4 * vg_sb_ms {
            return 0;
        }
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    if vg_mp_kpend == 1 && vg_mp_kcv == view && mem_eq(parent, bufaddr(vg_mp_kpar), 32) == 1 {
        return 0;
    }
    if vg_mp_rv == view && mem_eq(parent, bufaddr(vg_mp_rp), 32) == 1 {
        vg_n_mp_fall = vg_n_mp_fall + 1;
        return 2;
    }
    if vg_mp_kick(parent, view, sx_hook_epoch) == 1 {
        return 0;
    }
    vg_n_mp_fall = vg_n_mp_fall + 1;
    return 2;
}

// A block to verify of view v: our union (a hit) or not (counted once a view).
fn vg_mp_seen(d32: u64, v: u64) -> u64 {
    if v == vg_mp_sv {
        return 0;
    }
    let k = 0;
    while k < VG_MP_H fuel VG_MP_H {
        if vg_mp_hv[k] == v {
            vg_mp_sv = v;
            if mem_eq(bufaddr(vg_mp_hd) + 32 * k, d32, 32) == 1 {
                vg_n_mp_hit = vg_n_mp_hit + 1;
            } else {
                vg_n_mp_miss = vg_n_mp_miss + 1;
            }
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

@legacy;
