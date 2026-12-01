// v2_nrun.tl: the owner run's counters (prefix v2nr_; TL_V2_NRUN,
// docs/engine/disk3.md 11): store/v2.tl rewrites the run and counts each
// merge's work in the per-merge counters (v2nr_sget, v2nr_sset); this file
// maps them for the merge child, sums them at each adoption or in-line merge
// and puts them on the X mstat line (store/v2_merge.tl v2oc_line). The merge
// and the WAL call it through one-line hooks (v2nr_open, v2nr_inl_done,
// v2nr_adopt, v2nr_fields, v2nr_kid, v2nr_mt0).
//
// The merge owner (the node, or disk3's stager) maps the run's shared
// counters once at the WAL's open, before anything forks (v2nr_open); a
// merge child (v2nr_kid) writes them, and each merge's counters, summed
// at the adoption (v2nr_adopt), go on the adoption's X mstat line
// (v2oc_say: its nr_ fields) with TL_D3X_LOG=1; an in-line merge, which
// has no adoption, prints the same line (v2oc_line) with k=0 and the
// counters' words 0.

@deterministic;

var v2nr_kid: u64;                // in a forked merge child the forking process's pid, else 0
var v2nr_mt0: u64;                // an in-line merge's start (ns)
var v2nr_cum: [u64; 32];          // totals: the per-merge counters (0-18), then 27 in-line merges | 28 merges
var v2nr_pv: [u64; 16];
var v2nr_lb: [u8; 192] = " nr_runs= nr_oldp= nr_pr= nr_ph= nr_pw= nr_recs= nr_fill_pm= nr_ms= nr_old= fs_ms= merge_ms= nr_inline= nr_keep= nr_whole=";
const V2NR_S_MNS = 16;

// At the WAL's open, before anything forks: the counters' page mapped once.
fn v2nr_open() -> u64 {
    if v2nr_mode == 0 {
        return 0;
    }
    if v2nr_st == 0 {
        v2nr_set_st(v2wd_shm(4096));
    }
    return 0;
}

// An in-line merge's end (v2m_done, not in a merge child).
fn v2nr_inl_done() -> u64 {
    if v2nr_mode == 0 || v2nr_kid != 0 {
        return 0;
    }
    v2nr_sset(V2NR_S_MNS, wsub(v2r_ns(), v2nr_mt0));
    v2nr_cum[27] = wadd(v2nr_cum[27], 1);
    return v2nr_adopt(v2_gen, 1);
}

// The merge's counters into the totals.
fn v2nr_take() -> u64 {
    let k = 0;
    while k < 19 fuel 19 {
        if k != 14 {
            v2nr_cum[k] = wadd(v2nr_cum[k], v2nr_sget(k));
        }
        k = k + 1;
    }
    v2nr_cum[28] = wadd(v2nr_cum[28], 1);
    return 0;
}

// The merge owner, once generation g is adopted (v2m_adopt, or after an
// in-line merge: inl 1): the merge's counters.
fn v2nr_adopt(g: u64, inl: u64) -> u64 {
    if v2nr_mode == 0 {
        return 0;
    }
    v2nr_take();
    return v2nr_report(g, inl);
}

// This merge's nr_ fields (TL_D3X_LOG=1): its counters (fill: bytes used,
// header and directory included, in permille of the pages' 4,096 bytes)
// and the total of in-line merges; an adoption's go on
// its X mstat line (v2oc_say calls v2nr_fields), an in-line merge's (inl
// 1, or no counters page) on the same line with k=0 and the counters'
// words 0 (v2oc_line).
fn v2nr_report(g: u64, inl: u64) -> u64 {
    if v2nr_log != 1 {
        return 0;
    }
    let pw = v2nr_sget(V2NR_S_PW);
    let k = 0;
    while k < 4 fuel 4 {
        v2nr_pv[k] = v2nr_sget(k);
        k = k + 1;
    }
    v2nr_pv[4] = pw;
    v2nr_pv[5] = v2nr_sget(V2NR_S_RECS);
    v2nr_pv[6] = 0;
    let dv = wmul(pw, 4096);
    if dv > 0 {
        v2nr_pv[6] = wmul(v2nr_sget(V2NR_S_USED), 1000) / dv;
    }
    v2nr_pv[7] = v2nr_sget(V2NR_S_NS) / 1000000;
    v2nr_pv[8] = v2nr_sget(V2NR_S_OLD);
    v2nr_pv[9] = v2nr_sget(V2NR_S_FSNS) / 1000000;
    v2nr_pv[10] = v2nr_sget(V2NR_S_MNS) / 1000000;
    v2nr_pv[11] = v2nr_cum[27];
    v2nr_pv[12] = v2nr_sget(V2NR_S_KEEP);
    v2nr_pv[13] = v2nr_sget(V2NR_S_WHOLE);
    if inl == 0 && v2oc_sh != 0 {
        return 0;
    }
    return v2oc_line(g, 0, 0);
}

// The merge's nr_ fields (v2nr_report) onto the line being written (TL_V2_NRUN).
fn v2nr_fields() -> u64 {
    if v2nr_mode == 0 {
        return 0;
    }
    let p = 0;
    let f = 0;
    while f < 14 && p < 192 fuel 14 {
        let n = 0;
        while p < 192 && n < 16 fuel 16 {
            let c = v2nr_lb[p];
            p = p + 1;
            n = n + 1;
            put(c);
            if c == '=' {
                break;
            }
        }
        put_num(v2nr_pv[f]);
        f = f + 1;
    }
    return 0;
}

// Totals (drivers): 0-18 the per-merge counters summed (store/v2.tl
// V2NR_S_*; 17 pages kept, 18 runs rewritten whole), 27 in-line merges
// (no merge child: simdisk's, a restart's, a close's), 28 merges.
fn v2nr_stat(i: u64) -> u64 {
    if i >= 32 {
        return 0;
    }
    return v2nr_cum[i];
}
