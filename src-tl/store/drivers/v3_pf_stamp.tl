// v3_pf_stamp.tl: deterministic forced-collision repro and regression test for
// store/v3_pf.tl's v3p_pg TOCTOU bug (exit 86 when another process bumps an
// aliased page id's mod-V2_PSN reuse stamp in v2_pcs between v3p_rdpages'
// v2_pc_hit and v3p_pg's recheck).
//
// Replaces store/v2_sim_batch.tl at link time so v2d_read_batch calls the real
// v2_pc_bump(pid + mult * V2_PSN) during the blocking read window with zero
// test hooks in store/v3_pf.tl or store/v2.tl.
//
// Usage: v3_pf_stamp MODE
//   0: Fa (account) page hit in v2_pc, bumped by pid + V2_PSN during cold Fs
//      read; two keys share the bumped Fa page, v3p_warm=0.
//   1: Fs (slot) page hit in v2_pc, bumped by pid + 2 * V2_PSN during cold Fa
//      read; two keys share the bumped Fs page, v3p_warm=1.
//   2: Fa page hit in v2_pc, bumped by pid + V2_PSN and page overwritten on
//      disk under reader mode (v2_rd_on): must not exit 86, must mark V3P_BAD
//      and v2_rd_bad() != 0, and must not decode unchecked bytes.


const V2DB_MAX = 65536;
const ST_SIM = 33554432;

var v2db_batches: u64;
var v2db_pages: u64;

var st_armed: u64;
var st_pid: u64;
var st_mult: u64;
var st_corrupt: u64;
var st_fired: u64;

var st_path: [u8; 4096];
var st_zero: [u8; 4096];
var st_a0: [u8; 20];
var st_a1: [u8; 20];
var st_s0: [u8; 32];
var st_s1: [u8; 32];
var st_v0: [u8; 32];
var st_v1: [u8; 32];
var st_bal: [u8; 32];
var st_hk: [u8; 32];
var st_hs: [u8; 32];
var st_want0: [u8; 136];
var st_want1: [u8; 136];
var st_got0: [u8; 136];
var st_got1: [u8; 136];
var st_swant0: [u8; 32];
var st_swant1: [u8; 32];
var st_sgot0: [u8; 32];
var st_sgot1: [u8; 32];
var st_fail: u64;

@total fn v2d_batch_open() -> u64 {
    return 0;
}

@span(offs, n * 8, pages, cap) fn v2d_read_batch(offs: u64, pages: u64, cap: u64, n: u64) -> u64 {
    if n > V2DB_MAX || n > cap / 4096 {
        return n;       // past the batch's bound: every page reads as bad, as a closed file's batch does
    }
    if v2d_isopen == V2dFile.Closed {
        return n;
    }
    v2db_batches = wadd(v2db_batches, 1);
    v2db_pages = wadd(v2db_pages, n);
    let bad = 0;
    let i = 0;
    while i < n fuel V2DB_MAX {
        let pg = mpt_sl(pages, cap, i * 4096, 4096);
        if v2d_read(load64(offs + i * 8), pg, 4096) != 0 {
            pf_zero(pg, 4096);
            bad = wadd(bad, 1);
        }
        i = i + 1;
    }
    if st_armed == 1 {
        st_armed = 0;
        // Exact mod-V2_PSN collision: another page id equal mod 2^20 bumps
        // the shared reuse stamp in v2_pcs while v3p_rdpages is in flight.
        v2_pc_bump(wadd(st_pid, wmul(st_mult, V2_PSN)));
        if st_corrupt == 1 {
            v2d_write(wmul(st_pid, 4096), bufaddr(st_zero), 4096);
        }
        st_fired = wadd(st_fired, 1);
    }
    return bad;
}

fn st_ok(c: u64, tag: u64) -> u64 {
    if c == 0 {
        if st_fail == 0 {
            put('F');
            put(' ');
            put_num(tag);
            put(10);
            flush();
        }
        st_fail = wadd(st_fail, 1);
    }
    return 0;
}

@span(a, n, b, n) fn st_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 136 fuel 136 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn st_setup() -> u64 {
    sd_init(ST_SIM, 1);
    mm_init();
    v2_config(64);
    v2r_config(1, 1);
    v2wd_reserve(4194304);
    v2w_config(32, 1048576, 0);
    st_path[0] = 0;
    st_ok(v2w_create(bufaddr(st_path), 1) == 0, 1);
    v2d_batch_open();

    let i = 0;
    while i < 20 fuel 20 {
        st_a0[i] = 0x11;
        st_a1[i] = 0x22;
        i = i + 1;
    }
    st_a0[19] = 1;
    st_a1[19] = 2;
    i = 0;
    while i < 32 fuel 32 {
        st_s0[i] = 0;
        st_s1[i] = 0;
        st_v0[i] = 0;
        st_v1[i] = 0;
        st_bal[i] = 0;
        i = i + 1;
    }
    st_s0[31] = 7;
    st_s1[31] = 9;
    st_v0[31] = 0x5A;
    st_v0[30] = 0xC3;
    st_v1[31] = 0x99;
    st_v1[30] = 0x42;
    st_bal[31] = 0x77;

    st_ok(v2_put_account(bufaddr(st_a0), 5, bufaddr(st_bal), bufaddr(v2_kempty), bufaddr(st_zero)) == 0, 2);
    st_bal[31] = 0x88;
    st_ok(v2_put_account(bufaddr(st_a1), 11, bufaddr(st_bal), bufaddr(v2_kempty), bufaddr(st_zero)) == 0, 3);
    st_ok(v2_put_slot(bufaddr(st_a0), bufaddr(st_s0), bufaddr(st_v0)) == 0, 4);
    st_ok(v2_put_slot(bufaddr(st_a0), bufaddr(st_s1), bufaddr(st_v1)) == 0, 5);
    st_ok(v2_finalize(1) == 0, 6);
    st_ok(v2m_merge() == 0, 7);
    return 0;
}

@span(addr, 20) fn st_fa_pid(addr: u64) -> u64 {
    st_keccak256(addr, 20, bufaddr(st_hk));
    let pos = v2x_find(V2Idx.Fa, 0, v2_k8(bufaddr(st_hk)));
    st_ok(pos != V2X_NONE, 10);
    if pos == V2X_NONE {
        return 0;
    }
    return v2x_pid(v2x_at(V2Idx.Fa, pos));
}

@span(addr, 20, slot, 32) fn st_fs_pid(addr: u64, slot: u64) -> u64 {
    st_keccak256(addr, 20, bufaddr(st_hk));
    st_keccak256(slot, 32, bufaddr(st_hs));
    let pos = v2x_find(V2Idx.Fs, v2_k8(bufaddr(st_hk)), v2_k8(bufaddr(st_hs)));
    st_ok(pos != V2X_NONE, 11);
    if pos == V2X_NONE {
        return 0;
    }
    return v2x_pid(v2x_at(V2Idx.Fs, pos));
}

fn main() -> u64 {
    let mode = mv_argnum(1, 0);
    st_setup();

    st_ok(v2_account(bufaddr(st_a0), bufaddr(st_want0)) == 1, 20);
    st_ok(v2_account(bufaddr(st_a1), bufaddr(st_want1)) == 1, 21);
    st_ok(v2_slot(bufaddr(st_a0), bufaddr(st_s0), bufaddr(st_swant0)) == 1, 22);
    st_ok(v2_slot(bufaddr(st_a0), bufaddr(st_s1), bufaddr(st_swant1)) == 1, 23);

    let pid_a = st_fa_pid(bufaddr(st_a0));
    let pid_s = st_fs_pid(bufaddr(st_a0), bufaddr(st_s0));
    st_ok(pid_a >= 2 && pid_s >= 2 && pid_a != pid_s, 24);

    if mode == 0 {
        v2_pc_clear();
        st_ok(v2_account(bufaddr(st_a0), bufaddr(st_got0)) == 1, 30);
        v3p_nopc = V3pPcache.Use;
        v3p_warm = 0;
        st_pid = pid_a;
        st_mult = 1;
        st_corrupt = 0;
        st_fired = 0;
        st_armed = 1;

        v3p_reset();
        st_ok(v3p_acct(bufaddr(st_a0)) == 0, 31);
        st_ok(v3p_acct(bufaddr(st_a1)) == 1, 32);
        st_ok(v3p_slotk(bufaddr(st_a0), bufaddr(st_s0)) == 2, 33);
        v3p_run();

        st_ok(st_fired == 1, 34);
        st_ok(v3p_pfstat(10) == 1, 35);
        st_ok((v3p_status(0) & V3P_BAD) == 0, 36);
        st_ok((v3p_status(1) & V3P_BAD) == 0, 37);
        st_ok((v3p_status(0) & V3P_PCHIT) == 0, 38);
        st_ok(v3p_out_acct(0, bufaddr(st_got0)) == 1, 39);
        st_ok(v3p_out_acct(1, bufaddr(st_got1)) == 1, 40);
        st_ok(v3p_out_slot(2, bufaddr(st_sgot0)) == 1, 41);
        st_ok(st_eq(bufaddr(st_want0), bufaddr(st_got0), 136), 42);
        st_ok(st_eq(bufaddr(st_want1), bufaddr(st_got1), 136), 43);
        st_ok(st_eq(bufaddr(st_swant0), bufaddr(st_sgot0), 32), 44);
    } else if mode == 1 {
        v2_pc_clear();
        st_ok(v2_slot(bufaddr(st_a0), bufaddr(st_s0), bufaddr(st_sgot0)) == 1, 50);
        v3p_nopc = V3pPcache.Use;
        v3p_warm = 1;
        st_pid = pid_s;
        st_mult = 2;
        st_corrupt = 0;
        st_fired = 0;
        st_armed = 1;

        v3p_reset();
        st_ok(v3p_slotk(bufaddr(st_a0), bufaddr(st_s0)) == 0, 51);
        st_ok(v3p_slotk(bufaddr(st_a0), bufaddr(st_s1)) == 1, 52);
        st_ok(v3p_acct(bufaddr(st_a0)) == 2, 53);
        v3p_run();

        st_ok(st_fired == 1, 54);
        st_ok(v3p_pfstat(10) == 1, 55);
        st_ok((v3p_status(0) & V3P_BAD) == 0, 56);
        st_ok((v3p_status(1) & V3P_BAD) == 0, 57);
        st_ok(v3p_out_slot(0, bufaddr(st_sgot0)) == 1, 58);
        st_ok(v3p_out_slot(1, bufaddr(st_sgot1)) == 1, 59);
        st_ok(v3p_out_acct(2, bufaddr(st_got0)) == 1, 60);
        st_ok(st_eq(bufaddr(st_swant0), bufaddr(st_sgot0), 32), 61);
        st_ok(st_eq(bufaddr(st_swant1), bufaddr(st_sgot1), 32), 62);
        st_ok(st_eq(bufaddr(st_want0), bufaddr(st_got0), 136), 63);
    } else if mode == 2 {
        v2_rd_on();
        v2_rd_clear();
        v2_pc_clear();
        st_ok(v2_account(bufaddr(st_a0), bufaddr(st_got0)) == 1, 70);
        v3p_nopc = V3pPcache.Use;
        v3p_warm = 0;
        st_pid = pid_a;
        st_mult = 1;
        st_corrupt = 1;
        st_fired = 0;
        st_armed = 1;

        v3p_reset();
        st_ok(v3p_acct(bufaddr(st_a0)) == 0, 71);
        st_ok(v3p_slotk(bufaddr(st_a0), bufaddr(st_s0)) == 1, 72);
        v3p_run();

        st_ok(st_fired == 1, 73);
        st_ok(v3p_pfstat(10) == 1, 74);
        st_ok((v3p_status(0) & V3P_BAD) != 0, 75);
        st_ok(v2_rd_bad() != 0, 76);
        st_ok(v3p_out_acct(0, bufaddr(st_got0)) == 0, 77);
        st_ok(v3p_out_slot(1, bufaddr(st_sgot0)) == 1, 78);
        st_ok(st_eq(bufaddr(st_swant0), bufaddr(st_sgot0), 32), 79);
    } else {
        st_ok(0, 99);
    }

    put('m'); put('o'); put('d'); put('e'); put('='); put_num(mode);
    put(' '); put('f'); put('i'); put('r'); put('e'); put('d'); put('='); put_num(st_fired);
    put(' '); put('r'); put('e'); put('r'); put('e'); put('a'); put('d'); put('s'); put('='); put_num(v3p_pfstat(10));
    put(' '); put('f'); put('a'); put('i'); put('l'); put('='); put_num(st_fail);
    put(10);
    flush();
    if st_fail != 0 {
        return 1;
    }
    return 0;
}
