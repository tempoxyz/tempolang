// v3_pf_dst.tl: store/v3_pf.tl's batched reads against store/v2.tl's own
// reads (tests/store/v3_pf.sh).
//
//   v3_pf_dst SEED BLOCKS BUCKET PRE PATH URING KEPT
// A datadir v2 with random contents (PD_NA accounts with up to PD_NS slots,
// puts, deletes, wipes, re-creations) grows block by block through the M2
// path: blocks finalized through the WAL into delta layers (merged into
// pages every 1-7 blocks or past a small layer budget; over a real file
// the merges run in a forked process and are adopted later), with KEPT 1
// also kept (rooted, unfinalized) layers, popped now and then and
// finalized from the bottom, and reopens (WAL recovery or after a clean
// close). Before a block, while its writes are staged (invisible to reads
// of the committed state) and after it, a batch of random keys (known and
// unknown accounts, known and unknown slots, duplicates) goes through
// v3p_run, with v2's page cache now and then emptied or ignored and
// v3p_warm on or off; every key's answer must equal v2_account's or
// v2_slot's at that moment (existence and bytes). PATH 0 is the
// simulated device (store/v2_sim_batch.tl: page by page); else a datadir
// file (store/v2_file_batch.tl: io_uring, or pread with URING 0).
// ARG 8: a store/v3_pf.tl canary (v3p_canary), which must make it fail.
// The last line: "v3_pf_dst seed= blocks= checks= keys= layer= pages=
// shared= pchits= ios= bad= kept= pops= ring= urpreads= fail=" (ring: 1
// the io_uring ring was up, 2 pread only), exit status 0 when fail=0.

const PD_NA = 48;
const PD_NS = 300;
const PD_SIM = 134217728;
const PD_KMAX = 6;

var pd_rng: u64;
var pd_fail: u64;
var pd_checks: u64;
var pd_addr: [u8; 1536];        // PD_NA * 32
var pd_raw: [u8; 9600];         // PD_NS * 32
var pd_unk: [u8; 32];
var pd_acc: [u8; 96];           // an account put: balance | code hash | cc
var pd_val: [u8; 32];
var pd_want: [u8; 136];
var pd_got: [u8; 136];
var pd_scr: [u8; 136];
var pd_root: [u8; 32];
var pd_path: [u8; 4096];
var pd_file: u64;
@capacity(6, drop) var pd_kn: u64;   // kept layers
var pd_kept: u64;
var pd_pops: u64;
var pd_put: [u8; 48];           // this batch: 1 put, 2 wiped, 3 wiped then put
var pd_words: [u8; 160] = "v3_pf_dst seed=| blocks=| checks=| keys=| layer=| pages=| shared=| pchits=| ios=| bad=| kept=| pops=| ring=| urpreads=| fail=|";

fn pd_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 160 && w < k fuel 160 {
        if pd_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 160 && pd_words[i] != '|' fuel 160 {
        put(pd_words[i]);
        i = i + 1;
    }
    return 0;
}

fn pd_r() -> u64 {
    let x = pd_rng;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    pd_rng = x;
    return x;
}

fn pd_below(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    return pd_r() % n;
}

fn pd_ok(c: u64, tag: u64) -> u64 {
    if c == 0 {
        pd_fail = wadd(pd_fail, 1);
        if pd_fail < 12 {
            put('F');
            put('A');
            put('I');
            put('L');
            put(' ');
            put_num(tag);
            put(10);
            flush();
        }
    }
    return 0;
}

@span(a, n, b, n) fn pd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        if pf_r8(a, n, i) != pf_r8(b, n, i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(p, 32) fn pd_rand32(p: u64, lz: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if i < lz {
            pf_w8(p, 32, i, 0);
        } else {
            pf_w8(p, 32, i, pd_r() & 255);
        }
        i = i + 1;
    }
    return 0;
}

@span(return, 32) fn pd_ap(a: u64) -> u64 {
    if a >= PD_NA {
        exit(70);
    }
    return mpt_sl(bufaddr(pd_addr), 1536, a * 32, 32);
}

@span(return, 32) fn pd_sp(s: u64) -> u64 {
    if s >= PD_NS {
        exit(70);
    }
    return mpt_sl(bufaddr(pd_raw), 9600, s * 32, 32);
}

@trusted("argv(i) into its own 4096-byte pd_path, at most 4000 bytes") fn pd_argv(i: u64) -> u64 {
    return argv(i, pd_path, 0, 4000);
}

@trusted("simdisk.tl's sd_init (@legacy): a fresh simulated device of PD_SIM bytes") fn pd_sim(seed: u64) -> u64 {
    sd_init(PD_SIM, seed);
    return 0;
}

fn pd_arg(i: u64, d: u64) -> u64 {
    if argc() <= i {
        return d;
    }
    let n = pd_argv(i);
    let v = 0;
    let j = 0;
    while j < n && j < 64 fuel 64 {
        let c = pd_path[j];
        if c >= '0' && c <= '9' {
            v = wadd(wmul(v, 10), c - '0');
        }
        j = j + 1;
    }
    return v;
}

// Account a exists once this batch is applied.
fn pd_exists(a: u64) -> u64 {
    if a >= PD_NA {
        return 0;
    }
    let f = pd_put[a];
    if f == 1 || f == 3 {
        return 1;
    }
    if f == 2 {
        return 0;
    }
    return v2_account(pd_ap(a), bufaddr(pd_scr));
}

fn pd_put_acct(a: u64) -> u64 {
    if a >= PD_NA {
        return 0;
    }
    let m = bufaddr(pd_acc);
    let nonce = pd_below(1000);
    pd_rand32(mpt_sl(m, 96, 0, 32), wadd(20, pd_below(13)));
    if pd_below(3) == 0 {
        rlp_copy_from(m, 96, 32, bufaddr(v2_kempty), 32, 0, 32);
    } else {
        pd_rand32(mpt_sl(m, 96, 32, 32), 0);
    }
    pd_rand32(mpt_sl(m, 96, 64, 32), 32);
    if pd_below(4) == 0 {
        pd_rand32(mpt_sl(m, 96, 64, 32), 0);
    }
    pd_ok(v2_put_account(pd_ap(a), nonce, mpt_sl(m, 96, 0, 32), mpt_sl(m, 96, 32, 32), mpt_sl(m, 96, 64, 32)) == 0, 1);
    if pd_put[a] == 2 {
        pd_put[a] = 3;
    } else if pd_put[a] == 0 {
        pd_put[a] = 1;
    }
    return 0;
}

fn pd_put_slot(a: u64, s: u64) -> u64 {
    let v = bufaddr(pd_val);
    if pd_below(4) == 0 {
        pd_rand32(v, 32);
    } else {
        pd_rand32(v, wadd(29, pd_below(4)));
        if pd_val[31] == 0 {
            pd_val[31] = 1;
        }
    }
    pd_ok(v2_put_slot(pd_ap(a), pd_sp(s), v) == 0, 2);
    return 0;
}

// A block's random writes, staged.
fn pd_stage() -> u64 {
    let a0 = 0;
    while a0 < PD_NA fuel PD_NA {
        pd_put[a0] = 0;
        a0 = a0 + 1;
    }
    let ops = wadd(1, pd_below(30));
    let k = 0;
    while k < ops && k < 100 fuel 100 {
        let a = pd_below(PD_NA) % PD_NA;
        let w = pd_below(100);
        if w < 10 {
            pd_put_acct(a);
        } else if w < 12 && pd_exists(a) == 1 {
            pd_ok(v2_del_account(pd_ap(a)) == 0, 3);
            pd_put[a] = 2;
            if pd_below(2) == 0 {
                pd_put_acct(a);
            }
        } else if w < 18 && pd_exists(a) == 1 {
            let n = wadd(20, pd_below(150));
            let j = 0;
            while j < n && j < 200 fuel 200 {
                pd_put_slot(a, pd_below(PD_NS));
                j = j + 1;
            }
        } else if pd_exists(a) == 1 {
            pd_put_slot(a, pd_below(PD_NS));
        }
        k = k + 1;
    }
    return 0;
}

// A batch of n random keys through v3p_run, every answer against v2's.
fn pd_check(n: u64) -> u64 {
    v3p_reset();
    let unk = bufaddr(pd_unk);
    let i = 0;
    while i < n && i < 16384 fuel 16384 {
        let w = pd_below(10);
        let a = pd_below(PD_NA);
        let s = pd_below(PD_NS);
        let r = 0;
        if w < 3 {
            r = v3p_acct(pd_ap(a));
        } else if w == 3 {
            pd_rand32(unk, 12);
            r = v3p_acct(mpt_sl(unk, 32, 12, 20));
        } else if w < 9 {
            r = v3p_slot(pd_ap(a), pd_sp(s));
        } else {
            pd_rand32(unk, 0);
            if pd_below(2) == 0 {
                r = v3p_slot(pd_ap(a), unk);
            } else {
                r = v3p_slot(mpt_sl(unk, 32, 12, 20), pd_sp(s));
            }
        }
        pd_ok(r != V3P_NONE, 10);
        i = i + 1;
    }
    if pd_below(3) == 0 {
        v2_pc_clear();
    }
    v3p_nopc = 0;
    if pd_below(4) == 0 {
        v3p_nopc = 1;
    }
    v3p_warm = pd_below(2);
    v3p_run();
    let want = bufaddr(pd_want);
    let got = bufaddr(pd_got);
    i = 0;
    while i < v3p_count() && i < 16384 fuel 16384 {
        let k = 0;
        while k < 136 fuel 136 {
            pd_want[k] = 0xA5;
            pd_got[k] = 0xA5;
            k = k + 1;
        }
        if v3p_kind(i) == V3P_ACCT {
            let g = v2_account(v3p_addrp(i), want);
            let p = v3p_out_acct(i, got);
            pd_ok(g == p, 11);
            pd_ok(pd_eq(want, got, 136), 12);
        } else {
            let g2 = v2_slot(v3p_addrp(i), v3p_slotp(i), mpt_sl(want, 136, 0, 32));
            let p2 = v3p_out_slot(i, mpt_sl(got, 136, 0, 32));
            pd_ok(g2 == p2, 13);
            pd_ok(pd_eq(want, got, 136), 14);
        }
        pd_checks = wadd(pd_checks, 1);
        i = i + 1;
    }
    return 0;
}

fn pd_reopen() -> u64 {
    pd_kn = 0;
    if pd_below(2) == 0 {
        pd_ok(v2w_close() == 0, 40);
    } else {
        v2w_drop();
    }
    pd_ok(v2w_open(bufaddr(pd_path)) == 0, 41);
    return 0;
}

fn main() -> u64 {
    let seed = pd_arg(1, 1);
    let blocks = pd_arg(2, 40);
    let bucket = pd_arg(3, 2);
    let pre = pd_arg(4, 1);
    let uring = pd_arg(6, 1);
    let kept = pd_arg(7, 1);
    v3p_canary = pd_arg(8, 0);
    let file = 0;
    if argc() > 5 {
        let pn = pd_argv(5);
        if pn < 4096 {
            pd_path[pn] = 0;
        }
        if pn != 1 || pd_path[0] != '0' {
            file = 1;
        }
    }
    if file == 0 {
        pd_path[0] = 0;
    }
    pd_file = file;
    if uring == 0 {
        ur_force_off();
    }
    pd_rng = wadd(wmul(seed, 2654435761), 12345);
    mm_init();
    v2_config(bucket);
    v2r_config(1, 1 - file);
    v2wd_reserve(8388608);
    v2w_config(1 + seed % 7, 65536 + (seed % 3) * 262144, 0);
    let i = 0;
    while i < PD_NA fuel PD_NA {
        pd_rand32(pd_ap(i), 12);
        i = i + 1;
    }
    i = 0;
    while i < PD_NS fuel PD_NS {
        pd_rand32(pd_sp(i), 0);
        if pd_below(2) == 0 {
            pd_rand32(pd_sp(i), 30);
        }
        i = i + 1;
    }
    if file == 0 {
        pd_sim(seed);
    }
    pd_ok(v2w_create(bufaddr(pd_path), pre) == 0, 30);
    let root = bufaddr(pd_root);
    let b = 1;
    while b <= blocks && b < 100000 fuel 100000 {
        if pd_below(6) == 0 {
            pd_check(wadd(1, pd_below(200)));
        }
        pd_stage();
        if pd_below(4) == 0 {
            pd_check(wadd(1, pd_below(200)));
        }
        if kept == 1 && (pd_kn > 0 || pd_below(2) == 0) {
            pd_ok(v2_root_pending(root) == 0, 31);
            if pd_below(8) == 0 {
                v2_abort();
            } else if pd_kn < PD_KMAX && v2_keep_root(b) == 0 {
                pd_kn = pd_kn + 1;
                pd_kept = wadd(pd_kept, 1);
            } else {
                v2_abort();
            }
        } else {
            pd_ok(v2_finalize(b) == 0, 32);
        }
        if pd_kn > 0 && pd_below(5) == 0 {
            pd_check(wadd(1, pd_below(100)));
            pd_ok(v2_unfin_pop() == 0, 33);
            if pd_kn > 0 {
                pd_kn = pd_kn - 1;
            }
            pd_pops = wadd(pd_pops, 1);
        }
        if pd_kn > 0 && (pd_kn >= 3 || pd_below(3) == 0) {
            pd_ok(v2_finalize_kept(v2_unfin_block(0)) == 0, 34);
            if pd_kn > 0 {
                pd_kn = pd_kn - 1;
            }
        }
        if pd_below(15) == 0 {
            pd_reopen();
        }
        pd_check(wadd(1, pd_below(300)));
        b = b + 1;
    }
    v2_unfin_drop();
    pd_ok(v2w_close() == 0, 42);
    pd_ok(v2w_open(bufaddr(pd_path)) == 0, 43);
    pd_check(2000);
    v2w_close();
    pd_word(0);
    put_num(seed);
    pd_word(1);
    put_num(blocks);
    pd_word(2);
    put_num(pd_checks);
    pd_word(3);
    put_num(v3p_stat(1));
    pd_word(4);
    put_num(v3p_stat(2));
    pd_word(5);
    put_num(v3p_stat(3));
    pd_word(6);
    put_num(v3p_stat(4));
    pd_word(7);
    put_num(v3p_stat(5));
    pd_word(8);
    put_num(v3p_stat(6));
    pd_word(9);
    put_num(v3p_stat(7));
    pd_word(10);
    put_num(pd_kept);
    pd_word(11);
    put_num(pd_pops);
    pd_word(12);
    put_num(ur_state);
    pd_word(13);
    put_num(ur_n_pread);
    pd_word(14);
    put_num(pd_fail);
    put(10);
    flush();
    if pd_fail != 0 {
        return 1;
    }
    return 0;
}
