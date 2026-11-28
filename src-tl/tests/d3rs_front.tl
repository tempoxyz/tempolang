// d3rs_front.tl: tests/node/state_disk3/run.sh's forked reader of seen
// slots (node/state_disk3_rds.tl), linked by tests/node/state_disk/build.sh
// with src-tl/tests/d3pf_front.tl, whose state_begin_block calls drs_tick.
// With TL_D3RS_T=1 (and TL_SPLITVAL=1, which reserves the reader slot) a
// child forked at the first block reads as the split mempool process does
// (st_fork_rd 3, node/state_disk3_rd.tl) while this process runs the
// nonce workload (commits, syncs before evictions, evictions under a small
// TL_V3_RT_MIB): over and over it opens a view (a block: one pinned epoch
// E), reads the pointer p at E, then
//   - the oracle: when the owner's published tables are newer than the
//     view (S > E, their ring pointer P > p), the hash h the ring table
//     holds at an index i in [p, P) was marked after E, so seen[h] at E is
//     0. Once the record table no longer holds seen[h] (evicted after its
//     sync; the view is held, in 20 ms naps, until one is found) it is read
//     (noted) and must be 0 unless the view moved on (a re-pin, as the
//     epoch bound makes it); the canary TL_D3R_SEEN=4 (the bound ignored)
//     answers the synced nonzero value at E, and this stops it
//     ("state_disk3: rd seen oracle differs", exit 75). The 5th view
//     (pinned a few ms after the first block, before almost every mark)
//     is held until the oracle reads or this process's parent is gone
//     (one last try at the final state): a seen entry written after E
//     stays in the record table for hundreds of commits under the 1 MiB
//     budget (CLOCK eviction; seeds 1 and 3 find one about 340 commits
//     in), more than the 2 s every later 8th view is held spans, so
//     without this hold a run reached the case only when a held view
//     happened to span the right commits;
//   - ring[i] at random and recent indices and the seen slot of the hash
//     each holds, and a fresh hash's seen slot, each noted as the handler
//     notes its own (the build's d_seen_note): with TL_D3R_SEEN=2 every
//     answer is compared with the store (node/state_disk3_rds.tl
//     d3rs_check), and the canary TL_D3R_SEEN=3 (the generation and held
//     words ignored) is stopped there while the builder fills the tables.
// Every 8 views a "state_disk3: rd seen ..." counter line (d3rs_log) and
// a "state_disk3: rd seen oracle checked <c> repinned <r> older <naps>" line. The child
// exits when this process is gone. Never linked into a node. @legacy like
// the front.

var drs_on: u64;
var drs_ready: u64;
var drs_rng: u64;
var drs_noc: u64;                 // oracle reads answered at E (checked)
var drs_nor: u64;                 // oracle reads that moved the view
var drs_nos: u64;                 // 20 ms naps without an oracle read
var drs_m3: [u8; 16] = " older ";
var drs_k: [u8; 16] = "TL_D3RS_T=";
var drs_b: [u8; 320];
var drs_m0: [u8; 48] = "state_disk3: rd seen oracle differs ";
var drs_m1: [u8; 48] = "state_disk3: rd seen oracle checked ";
var drs_m2: [u8; 16] = " repinned ";

fn drs_rand() -> u64 {
    let x = drs_rng;
    if x == 0 {
        x = 0x9E3779B97F4A7C15;
    }
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    drs_rng = x;
    return x;
}

fn drs_z(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 { store8(p + i, 0); i = i + 1; }
    return 0;
}

// The oracle at view e0 whose pointer was pe (see the top).
fn drs_oracle(n: u64, b: u64, pe: u64, e0: u64) -> u64 {
    if d3h_mem == 0 {
        return 0;
    }
    let hd = d3rs_hd();
    let g = pf_r64(hd, 64, 0);
    if g == 0 || (g & 1) == 1 || pf_r64(hd, 64, 8) != 1 {
        return 0;
    }
    let s = pf_r64(hd, 64, 16);
    let pp = pf_r64(hd, 64, 24);
    if s <= e0 || pp <= pe || pp >= D3H_CAP {
        return 0;
    }
    // the first such hash whose seen slot the record table no longer holds
    // (evicted since it was synced: the case the epoch bound is for)
    let h = b + 224;
    let i = pe;
    let found = 0;
    while i < pp && i < pe + 1024 && found == 0 fuel 1024 {
        v3t_cp32(h, 32, 0, d3h_rv(i), 32, 0);
        if pf_r64(hd, 64, 0) != g {
            return 0;
        }
        if v3t_zero(h) == 0 {
            d3h_sslot(h, b + 256);
            if v3t_rd_s(n, b + 256, b + 288, e0) == 0 {
                found = 1;
            }
        }
        if found == 0 {
            i = i + 1;
        }
    }
    if found == 0 {
        return 0;
    }
    d_seen_note(b + 256);
    bk_state_sload(n, b + 256, b + 288);
    if d3r_ev != e0 {
        drs_nor = drs_nor + 1;
        return 1;
    }
    drs_noc = drs_noc + 1;
    if v3t_zero(b + 288) == 0 {
        d3h_puts(bufaddr(drs_m0), 48);
        put_num(e0);
        put(32);
        put_num(s);
        put(32);
        put_num(i);
        put(32);
        put_num(d3h_be64(b + 288));
        put(10);
        flush();
        exit(75);
    }
    return 1;
}

fn drs_child() -> u64 {
    st_fork_rd = 3;
    let pp = syscall6(110, 0, 0, 0, 0, 0, 0);
    let n = bufaddr(d3h_naddr);
    let b = bufaddr(drs_b);
    let it = 0;
    while it < 100000000 fuel 100000000 {
        if syscall6(110, 0, 0, 0, 0, 0, 0) != pp {
            exit(0);
        }
        bk_state_begin_block(0, 0);
        let e0 = d3r_ev;
        drs_z(b, 32);
        store8(b + 31, 3);
        bk_state_sload(n, b, b + 32);
        let p = d3h_be64(b + 32);
        if p >= D3H_CAP {
            p = 0;
        }
        // the 5th view and every 8th from the 9th held while the owner
        // commits, syncs and evicts, until the oracle reads (at most about
        // 2 s; the 5th until it reads or the parent is gone, see the top);
        // the others read at once, 2 ms apart (the first four too, while
        // seed 1's builder fills the tables: TL_D3H_CHECK=2's canary is
        // caught there, before the owner holds them)
        let qn = 100;
        if it == 4 {
            qn = 100000000;
        }
        let q = qn;
        if it == 4 || (it > 4 && (it & 7) == 0) {
            q = 0;
        }
        while q < qn fuel 100000000 {
            v2wd_nap(20000);
            let gone = 0;
            if syscall6(110, 0, 0, 0, 0, 0, 0) != pp {
                gone = 1;
            }
            if d3r_ev != e0 || drs_oracle(n, b, p, e0) == 1 {
                q = qn;
            } else {
                drs_nos = drs_nos + 1;
                if gone == 1 {
                    q = qn;
                }
            }
            q = q + 1;
        }
        let k = 0;
        while k < 32 fuel 32 {
            let i = drs_rand() % (p + 400);
            if (k & 1) == 0 && p > 0 {
                let w = p;
                if w > 32 { w = 32; }
                i = p - 1 - drs_rand() % w;
            }
            if i < D3H_CAP {
                d3h_rslot(i, b + 64);
                bk_state_sload(n, b + 64, b + 96);
                if v3t_zero(b + 96) == 0 {
                    d3h_sslot(b + 96, b + 128);
                    d_seen_note(b + 128);
                    bk_state_sload(n, b + 128, b + 160);
                }
            }
            store64(b + 192, drs_rand());
            store64(b + 200, drs_rand());
            store64(b + 208, drs_rand());
            store64(b + 216, drs_rand());
            d3h_sslot(b + 192, b + 128);
            d_seen_note(b + 128);
            bk_state_sload(n, b + 128, b + 160);
            k = k + 1;
        }
        bk_state_abort();
        v2wd_nap(2000);
        if (it & 7) == 7 {
            d3rs_log();
            d3h_puts(bufaddr(drs_m1), 48);
            put_num(drs_noc);
            d3h_puts(bufaddr(drs_m2), 16);
            put_num(drs_nor);
            d3h_puts(bufaddr(drs_m3), 16);
            put_num(drs_nos);
            put(10);
            flush();
        }
        it = it + 1;
    }
    exit(0);
    return 0;
}

// At every block (the front's state_begin_block): the child forked once.
fn drs_tick() -> u64 {
    if drs_ready == 0 {
        drs_ready = 1;
        drs_on = d3_env_num(bufaddr(drs_k), 10, 0, 0);
        if drs_on == 1 && st_fork_rd == 1 {
            flush();
            let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
            if pid == 0 {
                drs_child();
            }
            drs_on = 2;
        }
    }
    return 0;
}
@legacy;
