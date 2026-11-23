// eng_reader: a forked reader of a store whose owner keeps committing
// (store/eng.tl eng_reader_on, kv.tl kv_reader_on: the split mempool
// process over a disk store, node/state_disk.tl), on a real file.
//
//   eng_reader PATH N ROUNDS MODE
//
// The owner imports N slots of one account (raw key i, value er_val(i, 0)),
// opens the store with a small pool and dirty budget (a checkpoint every
// commit, so pages it frees are reused within a few commits) and forks the
// reader. The reader reads the kept slots (i % 4 == 0, which no commit
// writes) in a pseudo-random order until the owner is done, each against
// its imported value, in a pool of 64 nodes so its reads keep going to the
// file. Meanwhile the owner commits ROUNDS blocks, each rewriting N / 32
// other slots and inserting N / 64 new ones (leaf splits), so the leaves
// that hold kept slots are copied, freed and reused under the reader's
// older tree.
//   MODE 0  the reader as the node runs it: every read right, and at least
//           one refresh (a page it reached was reused)
//   MODE 1  canary: no eng_reader_on (the reader reads through the
//           owner's pool and tree as forked): caught when it exits 83 or
//           reads a wrong value
//   MODE 2  canary: eng_vget does not read again after kv_bad
//           (eng_rd_canary): caught when a read is wrong (a stand-in's
//           absent slot)
//   MODE 3  after its reads the reader stages a write and commits: must
//           exit 68 (sd_ro) with the store as the owner left it
// Then the owner reopens the store and checks every slot (kept, rewritten,
// inserted) against its model. Last line:
//   eng_reader mode=.. reads=.. wrong=.. refreshes=.. rexit=.. commits=.. ok=..
// (MODE 0 and 3: ok=1 when all holds; MODE 1 and 2: ok=1 when caught).

var er_path: [u8; 4096];
var er_arg: [u8; 64];
var er_ts: [u8; 16];
var er_words: [u8; 96] = "eng_reader|mode|reads|wrong|refreshes|rexit|commits|ok|rounds|owner_bad|";

fn er_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, er_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l && j < 64 fuel 64 {
        let c = er_arg[j];
        if c < '0' || c > '9' {
            return v;
        }
        v = wadd(wmul(v, 10), c - '0');
        j = j + 1;
    }
    return v;
}

fn er_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 96 fuel 96 {
        let c = er_words[i];
        if c == '|' {
            if w == k {
                return 0;
            }
            w = w + 1;
        } else if w == k {
            mv_put(c);
        } else if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn er_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    er_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn er_be(dst: u64, v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(wadd(dst, i), 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(wadd(dst, 31 - i), (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// Slot i's value at version v: never zero.
fn er_val(dst: u64, i: u64, v: u64) -> u64 {
    er_be(dst, kv_mix(wadd(wadd(wmul(i, 1000003), v), 0x9E3779B97F4A7C15)) | 1);
    return 0;
}

fn er_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(wadd(a, i)) != load8(wadd(b, i)) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn er_addr(a: u64) -> u64 {
    let i = 0;
    while i < 20 fuel 20 {
        store8(wadd(a, i), (i * 11 + 7) & 255);
        i = i + 1;
    }
    return a;
}

// The reader: the shared words at sh: +0 the owner is done, +8 reads,
// +16 wrong, +24 refreshes. Never returns.
fn er_reader(sh: u64, n: u64, mode: u64, w: u64) -> u64 {
    if mode != 1 {
        if mode == 2 {
            eng_rd_canary = 1;
        }
        if eng_reader_on(64) != 0 {
            exit(66);
        }
    }
    let x = 88172645463325252;
    let reads = 0;
    let wrong = 0;
    let a = er_addr(wadd(w, 512));
    let q = n / 4;
    if q == 0 {
        exit(64);
    }
    while load64(sh) == 0 || reads < 1000 fuel 1099511627776 {
        x = x ^ (x << 13);
        x = x ^ (x >> 7);
        x = x ^ (x << 17);
        let i = wmul(x % q, 4);
        er_be(w, i);
        er_val(wadd(w, 64), i, 0);
        if eng_slot(a, w, wadd(w, 32)) != 1 || er_eq(wadd(w, 32), wadd(w, 64), 32) == 0 {
            wrong = wadd(wrong, 1);
        }
        reads = wadd(reads, 1);
        store64(wadd(sh, 8), reads);
        store64(wadd(sh, 16), wrong);
        store64(wadd(sh, 24), eng_rd_epoch());
    }
    if mode == 3 {
        er_be(w, 1);
        er_val(wadd(w, 64), 1, 77);
        eng_put_slot(a, w, wadd(w, 64));
        eng_commit(1000000);
        exit(0);
    }
    exit(0);
    return 0;
}

fn main() -> u64 {
    if argc() < 5 {
        exit(64);
    }
    let pl = argv(1, er_path, 0, 4095);
    er_path[pl] = 0;
    let n = er_argnum(2, 200000);
    let rounds = er_argnum(3, 60);
    let mode = er_argnum(4, 0);
    if n < 64 {
        n = 64;
    }
    let nw = n / 32;
    let ni = n / 64;
    let total = wadd(n, wmul(rounds, ni));
    arena_reserve(wadd(2147483648, wmul(total, 2048)));
    let w = arena_alloc(4096);
    let ver = arena_alloc(wmul(8, total));
    let a = er_addr(wadd(w, 1024));
    // the import: one account, n slots
    eng_config(0, 64);
    eng_config_ram(8);
    let rc = eng_bulk_begin(bufaddr(er_path), wadd(total, 1));
    er_be(wadd(w, 64), 0);
    er_be(wadd(w, 96), 1000);
    rc = rc | eng_bulk_account(a, 1, wadd(w, 96), wadd(w, 128), 0);
    let i = 0;
    while i < n fuel 1099511627776 {
        er_be(w, i);
        er_val(wadd(w, 32), i, 0);
        rc = rc | eng_bulk_slot(a, w, wadd(w, 32));
        i = wadd(i, 1);
    }
    rc = rc | eng_bulk_finish(0, 0, wadd(w, 256));
    eng_close();
    if rc != 0 {
        exit(65);
    }
    // the owner: a small pool and dirty budget (a checkpoint per commit),
    // checkpoint tails on the syncer as the node runs them
    eng_config_dirty(64);
    eng_config_defer(1);
    if eng_open(bufaddr(er_path), 8) != 0 {
        exit(65);
    }
    let sh = syscall6(9, 0, 4096, 3, 33, wsub(0, 1), 0);
    if sh > 18446744073709547520 {
        exit(65);
    }
    mv_flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        er_reader(sh, n, mode, wadd(w, 2048));
    }
    // the owner's blocks
    let x = 2463534242;
    let nx = n;
    let commits = 0;
    let r = 1;
    while r <= rounds fuel 1048576 {
        let k = 0;
        while k < nw fuel 1048576 {
            x = x ^ (x << 13);
            x = x ^ (x >> 17);
            x = x ^ (x << 5);
            x = x & 4294967295;
            let j = x % nx;
            if j % 4 == 0 {
                j = wadd(j, 1);
            }
            if j < nx {
                store64(wadd(ver, wmul(8, j)), r);
                er_be(w, j);
                er_val(wadd(w, 32), j, r);
                eng_put_slot(a, w, wadd(w, 32));
            }
            k = wadd(k, 1);
        }
        k = 0;
        while k < ni fuel 1048576 {
            store64(wadd(ver, wmul(8, nx)), r);
            er_be(w, nx);
            er_val(wadd(w, 32), nx, r);
            eng_put_slot(a, w, wadd(w, 32));
            nx = wadd(nx, 1);
            k = wadd(k, 1);
        }
        if eng_commit(r) != 0 {
            exit(65);
        }
        commits = wadd(commits, 1);
        r = wadd(r, 1);
    }
    store64(sh, 1);
    // the reader's exit status (wait4)
    let st = wadd(w, 3072);
    store64(st, 0);
    syscall6(61, pid, st, 0, 0, 0, 0);
    let rexit = (load64(st) >> 8) & 255;
    if (load64(st) & 127) != 0 {
        rexit = wadd(128, load64(st) & 127);
    }
    // the owner's state, reopened
    eng_close();
    let bad = 0;
    if eng_open(bufaddr(er_path), 8) != 0 {
        bad = 1;
    }
    i = 0;
    while i < nx && bad == 0 fuel 1099511627776 {
        er_be(w, i);
        er_val(wadd(w, 64), i, load64(wadd(ver, wmul(8, i))));
        if eng_slot(a, w, wadd(w, 32)) != 1 || er_eq(wadd(w, 32), wadd(w, 64), 32) == 0 {
            bad = wadd(bad, 1);
        }
        i = wadd(i, 1);
    }
    let reads = load64(wadd(sh, 8));
    let wrong = load64(wadd(sh, 16));
    let refr = load64(wadd(sh, 24));
    let ok = 0;
    if bad == 0 {
        if mode == 0 && rexit == 0 && wrong == 0 && refr > 0 && reads > 0 {
            ok = 1;
        }
        if mode == 3 && rexit == 68 && wrong == 0 {
            ok = 1;
        }
        if (mode == 1 || mode == 2) && (rexit == 83 || wrong > 0) {
            ok = 1;
        }
    }
    er_word(0);
    er_kv(1, mode);
    er_kv(2, reads);
    er_kv(3, wrong);
    er_kv(4, refr);
    er_kv(5, rexit);
    er_kv(6, commits);
    er_kv(9, bad);
    er_kv(7, ok);
    mv_put(10);
    mv_flush();
    if ok == 1 {
        return 0;
    }
    return 1;
}
@legacy;
