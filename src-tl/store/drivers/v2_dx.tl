// v2_dx.tl: datadir v2's delta adoption at scale (store/v2_merge.tl
// v2m_adopt), over a real file: a state of OWNERS accounts with SLOTS
// slots each filled through the WAL, then BLOCKS blocks that each change
// TOUCH random slots (a fifth deleted), merged by the forked merger every
// K blocks. So the index has many chunks and each merge rewrites a few:
// every adoption takes the child's delta (v2m_dx_ok) and reads again only
// the chunks it changed, checked against the adopted superblock whole
// (v2m_dxchk: v2m_dx_verify; a mismatch reads that superblock whole and
// counts in vbad, which must stay 0). Every 16 blocks
// 2,000 random slots are read back, then every slot after the last block,
// after a clean close and a reopen (which reads the superblock whole), and
// after one more block and merge over the reopened store.
//
//   v2_dx PATH SEED OWNERS SLOTS BLOCKS TOUCH K [WHOLE [CANARY]]   (PATH under 60 bytes)
//
// WHOLE 1 adopts every merge whole (v2m_dxoff: the old path), 2 takes the
// delta unchecked (both for timing), 3 ignores the child's index record so
// the changed chunks are read from their pages (checked; 4 unchecked).
// CANARY 62: the child's delta omits a page it freed (the check must find
// it: vbad > 0, every slot still read back right).
// TL_V2_NRUN=1 (store/v2.tl v2nr_, with TL_V2_NRUN_CHECK): the run owner,
// at the create and each open, is the owner with the most slots (dx_pick).
// Prints "v2_dx adopts=A delta=D whole=W reread=R chunks=C rebuilt=B
// ad_us=U reads=N fail=F ... vbad=V nr_runs=X nr_whole=Y nr_keep=Z" (B:
// chunks rebuilt from the child's ops; R: read again from their pages; V:
// delta adoptions the check found wrong; X, Y, Z: the owner's runs
// rewritten, rewritten whole and pages kept, store/v2_nrun.tl v2nr_stat).

const DX_NV = 16777216;
var dx_ver: [u8; 16777216];        // owner * slots + slot: 0 absent, else the value's version
var dx_path: [u8; 4096];
var dx_rng: u64;
var dx_no: u64;
var dx_ns: u64;
var dx_fail: u64;
var dx_reads: u64;
var dx_addr: [u8; 32];
var dx_slot: [u8; 32];
var dx_val: [u8; 32];
var dx_out: [u8; 32];
var dx_z: [u8; 32];
var dx_one: [u8; 32];

var dx_hk: [u8; 32];
var dx_words: [u8; 256] = "v2_dx adopts=| delta=| whole=| reread=| chunks=| ad_us=| reads=| fail=| rebuilt=| chain_us=| parse_us=| free_us=| meta_pages=| vbad=| nr_runs=| nr_whole=| nr_keep=|";

fn dx_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 256 && w < k fuel 256 {
        if dx_words[i] == '|' {
            w = w + 1;
        }
        i = i + 1;
    }
    while i < 256 && dx_words[i] != '|' && dx_words[i] != 0 fuel 256 {
        put(dx_words[i]);
        i = i + 1;
    }
    return 0;
}

fn dx_r() -> u64 {
    dx_rng = wadd(wmul(dx_rng, 6364136223846793005), 1442695040888963407);
    return dx_rng >> 17;
}

@total fn dx_mix(a: u64) -> u64 {
    let x = wmul(a ^ 0x9E3779B97F4A7C15, 0xBF58476D1CE4E5B9);
    x = x ^ (x >> 31);
    x = wmul(x, 0x94D049BB133111EB);
    return x ^ (x >> 29);
}

@span(return, 32) fn dx_mkaddr(o: u64) -> u64 {
    let p = bufaddr(dx_addr);
    store64(p, dx_mix(o + 1));
    store64(p + 8, dx_mix(o + 1000003));
    store64(p + 16, dx_mix(o + 77));
    store64(p + 24, 0);
    return p;
}

@span(return, 32) fn dx_mkslot(s: u64) -> u64 {
    let p = bufaddr(dx_slot);
    store64(p, dx_mix(s + 5));
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, s);
    return p;
}

@span(return, 32) fn dx_mkval(o: u64, s: u64, v: u64) -> u64 {
    let p = bufaddr(dx_val);
    store64(p, o + 1);
    store64(p + 8, s);
    store64(p + 16, v);
    store64(p + 24, 0);
    return p;
}

fn dx_ok(c: u64, tag: u64) -> u64 {
    if c == 0 {
        if dx_fail == 0 {
            put('F');
            put(' ');
            put_num(tag);
            put(10);
            flush();
        }
        dx_fail = wadd(dx_fail, 1);
    }
    return 0;
}

fn dx_vi(o: u64, s: u64) -> u64 {
    let i = wadd(wmul(o, dx_ns), s);
    if i >= DX_NV {
        dx_ok(0, 3);
        return 0;
    }
    return i;
}

fn dx_getv(o: u64, s: u64) -> u64 {
    return dx_ver[dx_vi(o, s)];
}

fn dx_setv(o: u64, s: u64, v: u64) -> u64 {
    dx_ver[dx_vi(o, s)] = v & 255;
    return 0;
}

// Slot s of owner o set to a new version (or deleted).
fn dx_put(o: u64, s: u64, del: u64) -> u64 {
    let v = 0;
    if del == 0 {
        v = dx_getv(o, s) + 1;
        if v > 255 {
            v = 1;
        }
    }
    dx_setv(o, s, v);
    let a = dx_mkaddr(o);
    let k = dx_mkslot(s);
    if v != 0 {
        dx_ok(v2_put_slot(a, k, dx_mkval(o, s, v)) == 0, 1);
    } else {
        dx_ok(v2_put_slot(a, k, bufaddr(dx_z)) == 0, 1);
    }
    return 0;
}

fn dx_check(o: u64, s: u64) -> u64 {
    let out = bufaddr(dx_out);
    let g = v2_slot(dx_mkaddr(o), dx_mkslot(s), out);
    dx_reads = wadd(dx_reads, 1);
    let v = dx_getv(o, s);
    if v == 0 {
        dx_ok(g == 0, 20);
    } else {
        dx_ok(g == 1, 21);
        if g == 1 {
            let w = dx_mkval(o, s, v);
            dx_ok(load64(out) == load64(w) && load64(out + 8) == load64(w + 8) && load64(out + 16) == load64(w + 16) && load64(out + 24) == 0, 22);
        }
    }
    return 0;
}

fn dx_check_all() -> u64 {
    let o = 0;
    while o < dx_no && o < 1024 fuel 1024 {
        let s = 0;
        while s < dx_ns && s < DX_NV fuel DX_NV {
            dx_check(o, s);
            s = s + 1;
        }
        o = o + 1;
    }
    return 0;
}

// TL_V2_NRUN (store/v2.tl v2nr_), before the create and each open: the
// run owner is the owner with the most slots in the model (owner 0 when
// none has any), as store/drivers/v2_dst.tl picks it.
fn dx_pick() -> u64 {
    let mode = v2nr_env_mode();
    if mode == 0 {
        return 0;
    }
    let best = 0;
    let bn = 0;
    let o = 0;
    while o < dx_no && o < 1024 fuel 1024 {
        let n = 0;
        let s = 0;
        while s < dx_ns && s < DX_NV fuel DX_NV {
            if dx_getv(o, s) != 0 {
                n = n + 1;
            }
            s = s + 1;
        }
        if n > bn {
            bn = n;
            best = o;
        }
        o = o + 1;
    }
    st_keccak256(dx_mkaddr(best), 20, bufaddr(dx_hk));
    return v2nr_config(bufaddr(dx_hk), mode);
}

fn dx_fin(b: u64) -> u64 {
    let rc = v2_finalize(b);
    dx_ok(rc == 0, 30);
    if rc != 0 {
        put('r');
        put('c');
        put(' ');
        put_num(rc);
        put(10);
        flush();
    }
    return rc;
}

fn main() -> u64 {
    let seed = mv_argnum(2, 1);
    let no = mv_argnum(3, 8);
    let ns = mv_argnum(4, 1000);
    let blocks = mv_argnum(5, 64);
    let touch = mv_argnum(6, 50);
    let k = mv_argnum(7, 4);
    let whole = mv_argnum(8, 0);
    let can = mv_argnum(9, 0);
    if no == 0 || ns == 0 || no > 1024 || wmul(no, ns) > DX_NV || touch > 100000 {
        put('?');
        put(10);
        flush();
        return 2;
    }
    dx_no = no;
    dx_ns = ns;
    dx_rng = wadd(wmul(seed, 2654435761), 99);
    if whole == 0 || whole == 3 {
        v2m_dxchk = V2On.On;
        v2x_check = V2On.On;
    }
    if can == 63 {
        v2x_nopatch = V2On.On;
    }
    if whole == 3 || whole == 4 {
        v2m_dxnoix = V2On.On;
    }
    if whole == 1 {
        v2m_dxoff = V2On.On;
    }
    if can == 62 {
        v2m_dxcan = V2On.On;
    }
    v2w_config(k, 1073741824, 268435456);
    // the path (store/lines.tl's mv_argv: at most 60 bytes)
    let pn = mv_argv(1);
    if pn == 0 || pn >= 60 {
        put('?');
        put(10);
        flush();
        return 2;
    }
    let q0 = 0;
    while q0 < pn && q0 < 60 fuel 60 {
        dx_path[q0] = mv_arg[q0];
        q0 = q0 + 1;
    }
    dx_path[pn] = 0;
    let path = bufaddr(dx_path);
    dx_pick();
    dx_ok(v2w_create(path, 0) == 0, 31);
    // the accounts, then every slot, 20,000 a block
    let b = 1;
    let o = 0;
    let one = bufaddr(dx_one);
    store8(one + 31, 1);
    while o < no && o < 1024 fuel 1024 {
        dx_ok(v2_put_account(dx_mkaddr(o), 1, one, bufaddr(v2_kempty), bufaddr(dx_z)) == 0, 2);
        o = o + 1;
    }
    let n = 0;
    o = 0;
    while o < no && o < 1024 fuel 1024 {
        let s = 0;
        while s < ns && s < DX_NV fuel DX_NV {
            dx_put(o, s, 0);
            n = wadd(n, 1);
            if n % 20000 == 0 {
                let rc0 = dx_fin(b);
                if rc0 != 0 {
                    return rc0;
                }
                b = wadd(b, 1);
            }
            s = s + 1;
        }
        o = o + 1;
    }
    let rc1 = dx_fin(b);
    if rc1 != 0 {
        return rc1;
    }
    b = wadd(b, 1);
    let ad0 = v2m_stat(1);
    let us0 = v2m_stat(10);
    let i = 0;
    while i < blocks && i < 100000 fuel 100000 {
        let j = 0;
        while j < touch && j < 100000 fuel 100000 {
            let ro = dx_r() % no;
            let rs = dx_r() % ns;
            let del = 0;
            if dx_r() % 5 == 0 {
                del = 1;
            }
            dx_put(ro, rs, del);
            j = j + 1;
        }
        let rc2 = dx_fin(b);
        if rc2 != 0 {
            return rc2;
        }
        b = wadd(b, 1);
        if i % 16 == 15 {
            let q = 0;
            while q < 2000 fuel 2000 {
                dx_check(dx_r() % no, dx_r() % ns);
                q = q + 1;
            }
        }
        i = i + 1;
    }
    let ad = wsub(v2m_stat(1), ad0);
    let us = wsub(v2m_stat(10), us0);
    dx_check_all();
    dx_ok(v2w_close() == 0, 32);
    dx_pick();
    dx_ok(v2w_open(path) == 0, 33);
    dx_check_all();
    let j2 = 0;
    while j2 < touch && j2 < 100000 fuel 100000 {
        dx_put(dx_r() % no, dx_r() % ns, 0);
        j2 = j2 + 1;
    }
    let rc3 = dx_fin(b);
    if rc3 != 0 {
        return rc3;
    }
    dx_ok(v2w_close() == 0, 34);
    dx_pick();
    dx_ok(v2w_open(path) == 0, 35);
    dx_check_all();
    dx_ok(v2w_close() == 0, 36);
    // every delta adoption matched its superblock whole (the canary's
    // must not)
    if can != 62 {
        dx_ok(v2m_stat(22) == 0, 37);
    }
    dx_word(0);
    put_num(ad);
    dx_word(1);
    put_num(v2m_stat(5));
    dx_word(2);
    put_num(v2m_stat(6));
    dx_word(3);
    put_num(v2m_stat(7));
    dx_word(4);
    put_num(v2m_stat(8));
    dx_word(8);
    put_num(v2m_stat(11));
    dx_word(5);
    put_num(us);
    dx_word(9);
    put_num(v2m_stat(12));
    dx_word(10);
    put_num(v2m_stat(13));
    dx_word(11);
    put_num(v2m_stat(14));
    dx_word(12);
    put_num(v2m_stat(15));
    dx_word(6);
    put_num(dx_reads);
    dx_word(7);
    put_num(dx_fail);
    dx_word(13);
    put_num(v2m_stat(22));
    dx_word(14);
    put_num(v2nr_stat(0));
    dx_word(15);
    put_num(v2nr_stat(18));
    dx_word(16);
    put_num(v2nr_stat(17));
    put(10);
    flush();
    if dx_fail != 0 {
        return 1;
    }
    return 0;
}
