// mc_x4: TL_XE=4's sealer Z and its leader L (src-tl/xe/xe_x4.tl: x4_hot,
// x4_leave, x4_fin, x4_take, x4_post, x4_wait on L; x4_zmain, x4_zserve,
// x4_zfacts on Z), the real functions at their own lines
// (tests/conc/x4.files), under the model checker (src-tl/tests/mc.tl).
// Every schedule up to PB preemptions:
//
//   mc_x4 B H G MODE PB RUNS TOUT DIE STRICT REF
//     L (participant 0) runs B blocks of H hot transactions and G general
//     ones as xe_x3.tl's hooks do: x4_hot (the hot segment's kept rows,
//     the block's facts and refs, the HOT post), the import's general
//     receipts (their kept rows and log lists, modelled below), the FIN
//     post (MODE 1: x4_leave in the import's last round; MODE 2: x4_fin
//     after it; MODE 0: none, G is 0 and the HOT post ends the block;
//     MODE 3: block b takes mode b % 3), x4_fin, then x4_take (the wait for
//     Z's answer, its receipts root and bloom into the import's). After the
//     last block L posts X4_STOP (the node never stops Z: it dies with L).
//     Z (participant 1) runs x4_zmain as it is. DIE b: Z dies before it
//     answers once it built block b's hot receipts (x4_zblk >= b): L must
//     see it (x4_wait's wait4 poll, past its 2 ms timeouts: TOUT 1) and
//     halt (exit 91, here mch_zdead) at block b rather than hang. REF b:
//     block b is a refused proposal (x4_fin(0): its answer is never
//     taken), so block b + 1's x4_hot must wait for it before it rewrites
//     the payload. STRICT 1: X4_C_OP and X4_C_N are payload like the rest
//     (by default they are synchronization words: x4_zserve reads them
//     before it knows which post they belong to, and L stores OP last, so
//     OP orders the payload of the post it names; see tests/conc/cases).
//
// Checks: the control page's payload and answer words, the refs, the kept
// rows and kept log lists are data (races: L writes a block's payload only
// once Z answered the last post, x4_hot's wait; Z reads it only after the
// sequence number; L reads the answer only after X4_C_DONE); REQ and DONE
// have one writer each; check 1: the receipts root L took is not the one
// its own inputs give; check 2: the bloom is not; check 3: a hot log list
// Z wrote into imp_kept_logs is not there after the answer; check 4: L
// halted on a Z that did not die, or at another block than DIE.
//
// Not modelled (stubs below): the receipts' bytes and their trie (x4_zhot,
// x4_zgen, xsl_val, xsl_root, xsl_bits1: hashes of exactly the inputs the
// real ones read, so a stale or torn read changes the root), the records
// (xe_src_rec: the ref itself; a ref's low bit marks a transferWithMemo).
// Shims (tests/conc/x4.files): x4_wait spins 2 loads, not 256, before it
// sleeps and polls wait4 every 2nd round, not every 64th (fewer scheduling
// points; the same handshake); its wait4 poll reads Z's participant state
// (mch_reaped) and its exit(X4_HALT) ends L (mch_zdead); x4_zmain returns
// on X4_STOP (as in the node, where x4_start's child block exits after it),
// and a hook before its answer lets a run kill it there (mch_zdie). x4_start's fork and mappings are the setup's.

const PR_MAXTX = 32768;
const X3_U32 = 4294967295;
const IMP_KEPT_REC = 2097152;
const IMP_MAX_TX = 65536;
const XR_K_SHIFT = 4;
const XR_K_MEMO = 2;
const XM_BASEFEE = 16;
const XM_PARTS = 40;
const XP_FEE = 1;
const XI_MAX = 2097152;
const XI_REC = 256;
const XE_NTOK = 4;
const XT_REC = 256;
const XSV_RAWC = 512;
const XBG_MAX = 131072;     // xe_src.tl's big store cap (MP_MAXTX): xe_x4.tl's raw-length checks
const XM_R_RECS = 1;
const XE_RES = 8;
const XR_SZ = 256;
const MX_LOGB = 65536;      // the kept log lists mapped (imp_kept_logs; the real one is IMP_KEPT_CAP)
const MX_MAXN = 16;

var xe_x4: u64;
machine X3Jset {
    Off, Set = 1;
    Off -> Set;
    * -> Off;
}
var x3_jset: X3Jset;
var imp_b_cut: u64;
var xpp_n: u64;
var imp_kept_used: u64;
var imp_kept: u64;
var imp_kept_logs: u64;
var xi_fm: u64;
var imp_bm_skip: u64;
var xm_base: u64;

var mx_b: u64;
var mx_h: u64;
var mx_g: u64;
var mx_mode: u64;
var mx_die: u64;
var mx_strict: u64;
var mx_ref: u64;
var mx_zacc: u64;           // Z: xsl_val's running hash (the stub's trie)
var mx_cells: [u8; 512];    // L: x3_cell(i): status | gas used << 8
var mx_refs: [u64; 64];     // L: xpp_ref(i)
var mx_misc: [u8; 512];     // L: xe_misc
var mx_fmrec: [u8; 256];    // L: xi_rec(xi_fm)
var mx_trec: [u8; 1024];    // L: xi_trec(t) at 256 t
var mx_skip: [u8; 65536];   // L: imp_skip (nothing skipped)
var mx_rroot: [u8; 32];     // L: imp_b_rroot
var mx_bloom: [u8; 256];    // L: imp_bloom
var mx_ebl: [u8; 256];      // L: the bloom expected
var mx_fld: [u8; 32];       // L: a facts field as x4_put20 puts it
var mx_koff: [u64; 64];     // L: hot k's log list offset
var mx_lo: [u64; 64];       // L: general position j's log list offset
var mx_cum: [u64; 64];      // L: cumulative gas at position k

// ---- shims and stubs the real xe_x4 functions call ----

@trusted("mc harness") fn mx_f(a: u64, b: u64) -> u64 {
    return mc_mix(wadd(wmul(a, 1099511628211), b));
}

@trusted("mc harness: x4_start's fork and mappings are mch_setup's") fn x4_start() -> u64 {
    mc_fail(9, 0, 0);
    return 1;
}

@trusted("mc harness: a clock that is never 0 (x4_fin's t0)") fn imp_now_us() -> u64 {
    return 1;
}

@trusted("mc harness: the shared kept rows mch_setup maps") @span(return, IMP_KEPT_REC) fn imp_kept_m() -> u64 {
    return imp_kept;
}

@trusted("mc harness") @span(return, IMP_MAX_TX) fn imp_skip_m() -> u64 {
    return bufaddr(mx_skip);
}

@trusted("mc harness") @span(return, 32) fn imp_b_rroot_m() -> u64 {
    return bufaddr(mx_rroot);
}

@trusted("mc harness") @span(return, 256) fn imp_bloom_m() -> u64 {
    return bufaddr(mx_bloom);
}

@trusted("mc harness") @span(return, XE_RES) fn x3_cell(i: u64) -> u64 {
    if i >= 64 {
        mc_fail(9, i, 1);
    }
    return bufaddr(mx_cells) + 8 * (i & 63);
}

@trusted("mc harness") fn xpp_ref(i: u64) -> u64 {
    return mx_refs[i & 63];
}

@trusted("mc harness: a record is its ref (nobody dereferences it here)") @span(return, XR_SZ) fn xe_src_rec(r: u64) -> u64 {
    return r;
}

@trusted("mc harness: a ref's low bit marks a transferWithMemo") fn xr_flags(r: u64) -> u64 {
    if (r & 1) == 1 {
        return XR_K_MEMO << XR_K_SHIFT;
    }
    return 0;
}

@trusted("mc harness: no raw bytes (the receipts' type byte is 256: legacy)") fn xr_raw_len(r: u64) -> u64 {
    return 0;
}

@trusted("mc harness") @span(return, n) fn xe_src_raw(r: u64, n: u64) -> u64 {
    mc_fail(9, r, 2);
    return 0;
}

@trusted("mc harness") @span(return, 512) fn xe_misc() -> u64 {
    return bufaddr(mx_misc);
}

@trusted("mc harness") @span(return, XI_REC) fn xi_rec(i: u64) -> u64 {
    return bufaddr(mx_fmrec);
}

@trusted("mc harness") @span(return, XT_REC) fn xi_trec(t: u64) -> u64 {
    return bufaddr(mx_trec) + 256 * (t & 3);
}

// Copies and compares through the hooks (raw on memory not registered).
@trusted("mc harness: xe/xe_nb.tl's xe_cp32 through the hooks") @span(d, 32, s, 32) fn xe_cp32(d: u64, s: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        mc_hst(d + 8 * i, mc_hld(s + 8 * i));
        i = i + 1;
    }
    return 0;
}

@trusted("mc harness: xe/xe_nb.tl's xe_cp20 through the hooks") @span(d, 20, s, 20) fn xe_cp20(d: u64, s: u64) -> u64 {
    mc_hst(d, mc_hld(s));
    mc_hst(d + 8, mc_hld(s + 8));
    mc_hst(d + 12, mc_hld(s + 12));
    return 0;
}

@trusted("mc harness: xe/xe_kern.tl's xe_eq32 through the hooks") @span(a, 32, b, 32) fn xe_eq32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 4 fuel 4 {
        if mc_hld(a + 8 * i) != mc_hld(b + 8 * i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// TL_XE_RSEAL's list (xe_x4.tl x4_zitem, x4_zlist): never reached, the
// harness's requests ask for no list (X4_C_BODY 0)
@span(raw, rl) fn x4_zitem(o: u64, raw: u64, rl: u64) -> u64 {
    return 0;
}
fn x4_zlist(bo: u64, blk: u64) -> u64 {
    return 6;
}
@trusted("mc harness: rlp.tl's rlp_copy (whole words) through the hooks") @span(dst, n, src, n) fn rlp_copy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n && i < 4096 fuel 512 {
        mc_hst(dst + i, mc_hld(src + i));
        i = i + 8;
    }
    return 0;
}

// The stub's bits of n bytes at a: a hash of the words that hold them.
@trusted("mc harness: xe_seal.tl's xsl_bits1, a hash of the bytes' words") @span(a, n) fn xsl_bits1(a: u64, n: u64) -> u64 {
    let h = n;
    let i = 0;
    while i < n && i < 32 fuel 4 {
        h = mx_f(h, mc_hld(a + i));
        i = i + 8;
    }
    return h | 1;
}

@trusted("mc harness") @span(bl, 256) fn xsl_bzero(bl: u64) -> u64 {
    let i = 0;
    while i < 256 fuel 32 {
        store64(bl + i, 0);
        i = i + 8;
    }
    return 0;
}

@trusted("mc harness") fn xsl_init() -> u64 {
    return 0;
}

@trusted("mc harness") fn keccak_use_jit() -> u64 {
    return 0;
}

@trusted("mc harness") fn xm_attach(mask: u64) -> u64 {
    return 0;
}

// Z's facts as its receipts would use them: the token columns' bits
// (x4_zfacts's cache; the fee manager's bits are xe_seal.tl's since the
// one hot receipt encoder, outside the protocol).
@trusted("mc harness") fn mx_zf() -> u64 {
    let h = 0;
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        h = mx_f(h, x4_tbits[t]);
        t = t + 1;
    }
    return h;
}

@trusted("mc harness: hot receipt k's value") fn mx_hv(k: u64, rf: u64, g: u64, cum: u64, koff: u64, facts: u64, bf: u64, fee: u64) -> u64 {
    return mx_f(mx_f(mx_f(mx_f(mx_f(mx_f(mx_f(k, rf), g), cum), koff), facts), bf), fee);
}

@trusted("mc harness: a general receipt's value") fn mx_gv(typ: u64, st: u64, cum: u64, lo: u64, ll: u64, lw: u64) -> u64 {
    return mx_f(mx_f(mx_f(mx_f(mx_f(typ, st), cum), lo), ll), lw);
}

@trusted("mc harness: the first word of hot k's log list") fn mx_lw(rf: u64, k: u64) -> u64 {
    return mx_f(wadd(rf, 77), k);
}

// Z's hot receipt k: its value (8 bytes) at o in Z's buffer, its log list's
// first word into imp_kept_logs at koff (as the real one writes the list
// there), its bloom bits.
@trusted("mc harness: x4_zhot's stub over exactly its inputs") fn x4_zhot(k: u64, r: u64, rf: u64, g: u64, cum: u64, o: u64, koff: u64) -> u64 {
    let v = mx_hv(k, rf, g, cum, koff, mx_zf(), x4_rd(X4_C_BF), x4_rd(X4_C_FEE));
    store64(mem_sl(x4_vbm(), X4_VB, o, 8), v);
    if koff + 8 <= MX_LOGB {
        mc_hst(imp_kept_logs + koff, mx_lw(rf, k));
    }
    let i = (wadd(wmul(rf, 7), k)) & 255;
    x4_zhbl[i] = x4_zhbl[i] | (1 << (k & 7));
    return 8;
}

@trusted("mc harness: x4_zgen's stub over exactly its inputs (the log list's first word read)") fn x4_zgen(typ: u64, st: u64, cum: u64, lo: u64, ll: u64, o: u64) -> u64 {
    let lw = 0;
    if ll >= 8 && lo + 8 <= MX_LOGB {
        lw = mc_hld(imp_kept_logs + lo);
    }
    store64(mem_sl(x4_vbm(), X4_VB, o, 8), mx_gv(typ, st, cum, lo, ll, lw));
    return 8;
}

@trusted("mc harness: xsl_val's stub: value k into the running hash") fn xsl_val(k: u64, p: u64, l: u64) -> u64 {
    mx_zacc = mx_f(mx_f(mx_f(mx_zacc, k), load64(p)), l);
    return 0;
}

@trusted("mc harness: xe_x4.tl's TL_XE4_Z2 is off here: Z roots alone") fn x4_z2start(me: u64) -> u64 {
    return 0;
}

@trusted("mc harness: x4_zroot without Z2 is xsl_root") @span(out, 32) fn x4_zroot(n: u64, out: u64) -> u64 {
    return xsl_root(n, out);
}

@trusted("mc harness: xsl_root's stub: the running hash of n values into out") @span(out, 32) fn xsl_root(n: u64, out: u64) -> u64 {
    mc_hst(out, mx_f(mx_zacc, n));
    mc_hst(out + 8, n);
    mc_hst(out + 16, 0);
    mc_hst(out + 24, 0);
    mx_zacc = 0;
    return 0;
}

// A reaped exit orders everything Z did before L's next step (its vector
// clock joins L's), as wait4 does.
@trusted("mc harness: x4_wait's wait4(Z, WNOHANG): Z's pid once its participant died") fn mch_reaped(pid: u64) -> u64 {
    if mc_alive(1) == 0 {
        if mc_me != 0 {
            mc_join(mc_me - 1, MC_PB0 + MC_PBW + PS_VC);
        }
        return pid;
    }
    return 0;
}

@trusted("mc harness: Z dies just before it answers, once it built block DIE's hot receipts") fn mch_zdie() -> u64 {
    if mx_die != 0 && x4_zblk >= mx_die {
        mc_die();
    }
    return 0;
}

// x4_wait's exit(X4_HALT) on a dead Z: L ends there (the node halts).
@trusted("mc harness: L's halt on a dead Z ends its participant") fn mch_zdead() -> u64 {
    if mc_me == 0 {
        return X4_E_ROOT;
    }
    if mx_die == 0 || x4_blk != mx_die {
        mc_fail(4, x4_blk, mx_die);
    }
    mc_result(wadd(57005, x4_blk));
    let p = mc_me - 1;
    mc_ev(p, ME_EXIT, 0, 0, 0);
    pws(p, PS_STATE, MCP_DONE);
    mc_sched(p);
    mc_me = 0;
    return mc_exit_now(0);
}

// ---- the run ----

@trusted("mc harness: the run root's setup as x4_start makes it (the kept receipts and the control region shared, REQ and DONE 0), Z's private buffer; then the ranges") fn mch_setup() -> u64 {
    xe_x4 = 1;
    x4_txr = 0;
    x4_lag = 0;
    imp_kept = xo_map(IMP_KEPT_REC, 0);
    imp_kept_logs = xo_map(MX_LOGB, 0);
    x4_sh = xo_map(X4_SHT, XO_POP);   // (xe_x4.tl x4_regm: the control region, then the block buffer)
    x4_vb = xo_map(X4_VBT, XO_PRIV);
    x4_bc = 1;
    x4_wr(X4_C_REQ, 0);
    x4_wr(X4_C_DONE, 0);
    x4_seq = 0;
    x4_started = 1;
    x4_pid = 1000001;
    xi_fm = 0;
    let sh = x4_sh;
    mc_shared(sh, X4_A_REF + 8 * 64);
    // the posts' payload (OP .. the token columns) and Z's answer
    mc_data(sh + X4_C_OP, X4_C_ERR - X4_C_OP);
    if mx_strict == 0 {
        // OP and N are read as synchronization words (see the header)
        mc_shared(sh + X4_C_OP, 8);
        mc_shared(sh + X4_C_N, 8);
    }
    mc_data(sh + X4_C_ERR, 1024 - X4_C_ERR);
    mc_data(sh + X4_A_REF, 8 * 64);
    mc_data(imp_kept, 32 * 64);
    mc_data(imp_kept_logs, MX_LOGB);
    mc_data_sc(1);
    return 0;
}

@trusted("mc harness") fn mch_np() -> u64 {
    return 2;
}

@trusted("mc harness") fn mx_mode_of(b: u64) -> u64 {
    if mx_mode == 3 {
        return b % 3;
    }
    return mx_mode;
}

// The field x4_put20 puts for the 20 bytes at s (into mx_fld) and its bits.
@trusted("mc harness") fn mx_fbits(s: u64) -> u64 {
    let d = bufaddr(mx_fld);
    store64(d, 0);
    store64(d + 8, 0);
    store64(d + 16, 0);
    store64(d + 24, 0);
    xe_cp20(d, s);
    return xsl_bits1(d, 20);
}

@trusted("mc harness: the facts Z's receipts must use, from L's own inputs") fn mx_lfacts() -> u64 {
    let h = 0;
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        h = mx_f(h, mx_fbits(bufaddr(mx_trec) + 256 * t + 12));
        t = t + 1;
    }
    return h;
}

@trusted("mc harness: L's block b on the real xe_x4 code") fn mx_block(b: u64) -> u64 {
    let m = mx_mode_of(b);
    let h = mx_h;
    let g = mx_g;
    if m == 0 {
        g = 0;
    }
    let n = h + g;
    // the selection: refs, result cells; the block's facts (private)
    let i = 0;
    let cum = 0;
    let koff = 0;
    while i < n && i < MX_MAXN fuel MX_MAXN {
        let gas = wadd(21000, wadd(wmul(b, 97), wmul(i, 13)));
        store64(bufaddr(mx_cells) + 8 * i, (gas << 8) | 1);
        mx_refs[i] = wadd(b << 12, i + 1);
        if i < h {
            cum = wadd(cum, gas);
            mx_cum[i] = cum;
            mx_koff[i] = koff;
            if (mx_refs[i] & 1) == 1 {
                koff = wadd(koff, X4_LOGM);
            } else {
                koff = wadd(koff, X4_LOGS);
            }
        }
        i = i + 1;
    }
    store64(bufaddr(mx_misc) + XM_BASEFEE, wadd(wmul(b, 7), 3));
    store64(bufaddr(mx_misc) + XM_PARTS, b & 1);
    store64(bufaddr(mx_fmrec) + 12, wadd(b, 0x1111));
    store64(bufaddr(mx_fmrec) + 20, 0x2222);
    let t = 0;
    while t < XE_NTOK fuel XE_NTOK {
        store64(bufaddr(mx_trec) + 256 * t + 12, wadd(wmul(b, 0x10001), t));
        store64(bufaddr(mx_trec) + 256 * t + 20, wadd(t, 0x3333));
        t = t + 1;
    }
    let k = 0;
    while k < 256 fuel 256 {
        mx_bloom[k] = 0;
        mx_ebl[k] = 0;
        k = k + 1;
    }
    xpp_n = n;
    x3_jset = X3Jset.Off;
    if x4_hot(h, n) != h {
        mc_fail(9, b, 3);
    }
    // xe_hot_put (x4_put): the kept counts; then the import's general
    // receipts, rows h .. n - 1, their log lists after the hot ones
    x3_jset = X3Jset.Set;
    imp_kept_used = x4_used;
    let j = h;
    while j < n && j < MX_MAXN fuel MX_MAXN {
        let gas = (load64(bufaddr(mx_cells) + 8 * j) >> 8) & X3_U32;
        cum = wadd(cum, gas);
        mx_cum[j] = cum;
        let lo = imp_kept_used;
        mx_lo[j] = lo;
        let row = imp_kept + 32 * j;
        mc_hst(row, 1);
        mc_hst(row + 8, cum);
        mc_hst(row + 16, gas);
        mc_hst(row + 24, lo);
        mc_hst(imp_kept_logs + lo, mx_f(b, wadd(j, 99)));
        imp_kept_used = wadd(lo, wadd(100, j));
        j = j + 1;
    }
    imp_b_cut = g;
    if m == 1 {
        if x4_leave() != 1 {
            mc_fail(9, b, 4);
        }
    }
    if b == mx_ref {
        // a refused proposal: no FIN past x4_leave's, its answer dropped
        // (the next x4_hot waits for it before it rewrites the payload)
        if x4_fin(0) != 0 {
            mc_fail(9, b, 5);
        }
        return 0;
    }
    let t0 = x4_fin(1);
    x4_take(t0);
    // the root L's own inputs give
    let facts = mx_lfacts();
    let bf = wadd(wmul(b, 7), 3);
    let fee = b & 1;
    let acc = 0;
    k = 0;
    while k < n && k < MX_MAXN fuel MX_MAXN {
        let v = 0;
        if k < h {
            v = mx_hv(k, mx_refs[k], (load64(bufaddr(mx_cells) + 8 * k) >> 8) & X3_U32, mx_cum[k], mx_koff[k], facts, bf, fee);
            let bi = (wadd(wmul(mx_refs[k], 7), k)) & 255;
            mx_ebl[bi] = mx_ebl[bi] | (1 << (k & 7));
        } else {
            let end = imp_kept_used;
            if k + 1 < n {
                end = mx_lo[k + 1];
            }
            v = mx_gv(256, 1, mx_cum[k], mx_lo[k], end - mx_lo[k], mx_f(b, wadd(k, 99)));
        }
        acc = mx_f(mx_f(mx_f(acc, k), v), 8);
        k = k + 1;
    }
    let root = mx_f(acc, n);
    if load64(bufaddr(mx_rroot)) != root || load64(bufaddr(mx_rroot) + 8) != n {
        mc_fail(1, b, load64(bufaddr(mx_rroot)));
    }
    k = 0;
    while k < 256 fuel 256 {
        if mx_bloom[k] != mx_ebl[k] {
            mc_fail(2, b, k);
        }
        k = k + 1;
    }
    k = 0;
    while k < h && k < MX_MAXN fuel MX_MAXN {
        if mc_hld(imp_kept_logs + mx_koff[k]) != mx_lw(mx_refs[k], k) {
            mc_fail(3, b, k);
        }
        k = k + 1;
    }
    return root;
}

@trusted("mc harness: L on the real xe_x4 code") fn mx_leader() -> u64 {
    let r = 0;
    let b = 1;
    while b <= mx_b && b < 16 fuel 16 {
        r = mx_f(r, mx_block(b));
        b = b + 1;
    }
    mc_result(r);
    // the harness's stop (the node's Z dies with L)
    mc_hst(x4_sh + X4_C_REQ, X4_STOP);
    mc_wake(0, x4_sh + X4_C_REQ, 1);
    return 0;
}

@trusted("raw syscall: getppid") fn mx_ppid() -> u64 {
    return syscall6(110, 0, 0, 0, 0, 0, 0);
}

@trusted("mc harness") fn mch_proc(p: u64) -> u64 {
    if p == 0 {
        return mx_leader();
    }
    return x4_zmain(mx_ppid());
}

fn main() -> u64 {
    mx_b = mv_argnum(1, 2);
    mx_h = mv_argnum(2, 2);
    mx_g = mv_argnum(3, 1);
    mx_mode = mv_argnum(4, 3);
    let pb = mv_argnum(5, 2);
    let runs = mv_argnum(6, 1000000);
    let tout = mv_argnum(7, 0);
    mx_die = mv_argnum(8, 0);
    mx_strict = mv_argnum(9, 0);
    mx_ref = mv_argnum(10, 0);
    if mx_b == 0 || mx_b > 15 || mx_h == 0 || mx_h > 8 || mx_g > 8 || mx_mode > 3 {
        return 2;
    }
    if runs == 0 {
        runs = 1000000;
    }
    mc_set_shard(mv_argnum(18, 0), mv_argnum(19, 1));
    let r = mc_explore(pb, runs, tout, 1);
    if mv_argnum(20, 0) == 1 {
        mc_dump_cov(2);
    }
    return r;
}
