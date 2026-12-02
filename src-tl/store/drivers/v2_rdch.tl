// v2_rdch.tl: a forked reader's view advances over a real file at scale
// (store/v2.tl v2_rd_load with TL_V2_RDCH: only the index chunks a merge
// rewrote read again). A state of OWNERS accounts with SLOTS slots each is
// filled through the WAL, then BLOCKS blocks each change TOUCH random slots
// (a fifth deleted), merged by the forked merger every K blocks, so the
// index has many chunks and each merge rewrites some. A reader forked after
// the fill (store/v2_merge.tl v2e_reserve, v2e_take) advances at every new
// generation (v2e_advance; the node waits up to 3 s for it after each
// adoption, so most advances move one generation) and checks a digest of
// every slot it iterates (v2_slots_iter: pages under its view's layers)
// against the one the node published for its view's newest block.
//
//   v2_rdch PATH SEED OWNERS SLOTS BLOCKS TOUCH K [KIND [CANARY [SX]]]   (PATH under 60 bytes)
//
// KIND 0: the reader loads only the index (v2_rd_index_only), 1: every TT
// page too (a reader that roots). CANARY 7: v2_canary 7 (each load keeps
// one changed chunk's old buffer; the digests must catch it). SX 1: the
// node publishes every adopted generation's index into a shared bank
// (store/v2.tl v2sx_map, v2sx_publish, as disk3's stager does) and the
// reader, waiting up to 250 ms for it (v2sx_view_ready), installs it; 2:
// every other generation only, so the reader also moves off a bank onto
// its own buffers (TL_V2_RDCH copies the bank's unchanged chunks). The
// reader
// prints "v2_rdch reader adv= checked= skipped= advreads= loads= kept=
// copied= read= full= fail= chunks= us= inst=" (advreads: pages its advances read;
// loads..us: store/v2.tl v2rc_stat 0-7, zero with TL_V2_RDCH=0; inst: banks
// installed; ldm_us, ldi_us: v2_rd_load's us in the meta chain and the
// indexes, store/v2.tl v2sx_stat 8 and 9, either way), the node
// "v2_rdch adopts=A dx=D dxbad=B rpl=R reader=S fail=F" (D adoptions from
// the merger's delta, B those that fell back to the whole read, R index
// chunks applied from the child's ops: store/v2_merge.tl v2m_stat 5, 21,
// 11; S the reader's exit status: 0 every
// check matched, 1 a digest differed, 3 an advance failed, 4 no check,
// 5 TL_V2_RDCH=2 found a kept chunk unlike its page: mis=, v2rc_stat 9).

const DX_NV = 16777216;
const RC_SHB = 262144;            // at 0: stop; 8: the reader's generation + 1; 16: 1 once the reader is done; from 32 16 per block b % 16382 (b + 1 | digest)
var dx_ver: [u8; 16777216];
var dx_path: [u8; 4096];
var dx_rng: u64;
var dx_no: u64;
var dx_ns: u64;
var dx_fail: u64;
var dx_addr: [u8; 32];
var dx_slot: [u8; 32];
var dx_val: [u8; 32];
var dx_z: [u8; 32];
var dx_one: [u8; 32];
var dx_kk: [u8; 32];
var dx_vv: [u8; 32];
var dx_vw: [u8; 48];
var rc_dg: u64;                   // the model's digest
var rc_sh: u64;                   // RC_SHB shared with the reader
var rc_advrd: u64;

var rc_words: [u8; 160] = "v2_rdch reader adv=| checked=| skipped=| advreads=| loads=| kept=| copied=| read=| full=| fail=| chunks=| us=| inst=| ldm_us=| ldi_us=| mis=|";
var rc_words2: [u8; 160] = "v2_rdch adopts=| dx=| dxbad=| rpl=| reader=| fail=|";

@span(w, 160) fn rc_word(w: u64, k: u64) -> u64 {
    let i = 0;
    let j = 0;
    while i < 160 && j < k fuel 160 {
        if load8(w + i) == '|' {
            j = j + 1;
        }
        i = i + 1;
    }
    while i < 160 && load8(w + i) != '|' && load8(w + i) != 0 fuel 160 {
        put(load8(w + i));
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

// A slot's part of the digest.
@total fn rc_h(o: u64, s: u64, v: u64) -> u64 {
    return dx_mix(((o & 1023) << 40) | ((s & 0xFFFFFFFF) << 8) | (v & 255));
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
        dx_fail = wadd(dx_fail, 1);
        return 0;
    }
    return i;
}

// Slot s of owner o set to a new version (or deleted), the digest kept.
fn dx_put(o: u64, s: u64, del: u64) -> u64 {
    let i = dx_vi(o, s);
    let old = dx_ver[i];
    let v = 0;
    if del == 0 {
        v = old + 1;
        if v > 255 {
            v = 1;
        }
    }
    if old != 0 {
        rc_dg = wsub(rc_dg, rc_h(o, s, old));
    }
    if v != 0 {
        rc_dg = wadd(rc_dg, rc_h(o, s, v));
    }
    dx_ver[i] = v & 255;
    let a = dx_mkaddr(o);
    let k = dx_mkslot(s);
    if v != 0 {
        dx_ok(v2_put_slot(a, k, dx_mkval(o, s, v)) == 0, 1);
    } else {
        dx_ok(v2_put_slot(a, k, bufaddr(dx_z)) == 0, 1);
    }
    return 0;
}

fn rc_shr(off: u64) -> u64 {
    if rc_sh == 0 || off > RC_SHB - 8 {
        return 0;
    }
    return pf_r64(rc_sh, RC_SHB, off);
}

fn rc_shw(off: u64, v: u64) -> u64 {
    if rc_sh == 0 || off > RC_SHB - 8 {
        return 0;
    }
    return pf_w64(rc_sh, RC_SHB, off, v);
}

// Block b finalized: its digest published (the digest, then its mark).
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
        return rc;
    }
    let o = 32 + 16 * (b % 16382);
    rc_shw(o + 8, rc_dg);
    rc_shw(o, wadd(b, 1));
    return 0;
}

// The digest the node published for block b (waits up to 2 s), or V2_NONE.
fn rc_dig_get(b: u64) -> u64 {
    let o = 32 + 16 * (b % 16382);
    let w = 0;
    while w < 4000 fuel 4000 {
        if rc_shr(o) == wadd(b, 1) {
            return rc_shr(o + 8);
        }
        v2wd_nap(500);
        w = w + 1;
    }
    return V2_NONE;
}

// The digest of every slot the store iterates now.
fn rc_dig_store() -> u64 {
    let d = 0;
    let o = 0;
    let kk = bufaddr(dx_kk);
    let vv = bufaddr(dx_vv);
    while o < dx_no && o < 1024 fuel 1024 {
        let t = v2_slots_iter(dx_mkaddr(o));
        let n = 0;
        while n < DX_NV && v2_next(t, kk, vv) == 1 fuel DX_NV {
            let ver = load64(vv + 16);
            if load64(vv) != 0 || ver != 0 {
                if load64(vv) != o + 1 || ver == 0 || ver > 255 {
                    // a value no slot of this owner holds
                    d = wadd(d, 1);
                } else {
                    d = wadd(d, rc_h(o, load64(vv + 8), ver));
                }
            }
            n = n + 1;
        }
        v2_slots_end(t);
        o = o + 1;
    }
    return d;
}

@span(w, 160) fn rc_put(w: u64, k: u64, v: u64) -> u64 {
    rc_word(w, k);
    put_num(v);
    return 0;
}

// The reader: see the header; its exit status (main returns it).
fn rc_reader(slot: u64, ppid: u64, kind: u64) -> u64 {
    v2wd_pdeath(ppid);
    if kind == 0 {
        v2_rd_index_only();
    }
    let p = v2e_take(slot);
    if p == 0 {
        return 3;
    }
    let w0 = bufaddr(rc_words);
    let adv = 0;
    let chk = 0;
    let skip = 0;
    let bad = 0;
    let vw = bufaddr(dx_vw);
    let it = 0;
    while bad == 0 && it < 100000 fuel 100000 {
        it = it + 1;
        let w = 0;
        while w < 20000 && v2l_view_word(1) == v2_gen && rc_shr(0) == 0 fuel 20000 {
            v2wd_nap(500);
            w = w + 1;
        }
        if v2l_view_word(1) == v2_gen {
            break;
        }
        let w2 = 0;
        while w2 < 500 && v2sx_view_ready() == 0 fuel 500 {
            v2wd_nap(500);
            w2 = w2 + 1;
        }
        let r0 = v2_stat(0);
        if v2e_advance(slot) != 0 {
            bad = 3;
        } else {
            rc_advrd = wadd(rc_advrd, wsub(v2_stat(0), r0));
            adv = wadd(adv, 1);
            v2e_view(vw);
            let d = rc_dig_get(load64(vw + 40));
            if d == V2_NONE {
                skip = wadd(skip, 1);
            } else if d != rc_dig_store() || v2_bad != 0 {
                bad = 1;
            } else {
                chk = wadd(chk, 1);
            }
            rc_shw(8, wadd(v2_gen, 1));
        }
    }
    rc_put(w0, 0, adv);
    rc_put(w0, 1, chk);
    rc_put(w0, 2, skip);
    rc_put(w0, 3, rc_advrd);
    let k = 0;
    while k < 8 fuel 8 {
        rc_put(w0, wadd(k, 4), v2rc_stat(k));
        k = k + 1;
    }
    rc_put(w0, 12, v2sx_stat(0));
    rc_put(w0, 13, v2sx_stat(8));
    rc_put(w0, 14, v2sx_stat(9));
    rc_put(w0, 15, v2rc_stat(9));
    put(10);
    flush();
    rc_shw(16, 1);
    if bad == 0 && v2rc_stat(9) != 0 {
        bad = 5;
    }
    if bad == 0 && chk == 0 {
        bad = 4;
    }
    v2e_unpin(p);
    return bad;
}

fn main() -> u64 {
    let seed = mv_argnum(2, 1);
    let no = mv_argnum(3, 8);
    let ns = mv_argnum(4, 1000);
    let blocks = mv_argnum(5, 64);
    let touch = mv_argnum(6, 50);
    let k = mv_argnum(7, 4);
    let kind = mv_argnum(8, 0);
    let can = mv_argnum(9, 0);
    let sx = mv_argnum(10, 0);
    if no == 0 || ns == 0 || no > 1024 || wmul(no, ns) > DX_NV || touch > 100000 {
        put('?');
        put(10);
        flush();
        return 2;
    }
    dx_no = no;
    dx_ns = ns;
    dx_rng = wadd(wmul(seed, 2654435761), 99);
    if can == 7 {
        v2_canary = 7;
    }
    v2w_config(k, 1073741824, 268435456);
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
    rc_sh = v2wd_shm(RC_SHB);
    dx_ok(v2w_create(path, 0) == 0, 31);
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
                dx_fin(b);
                b = wadd(b, 1);
            }
            s = s + 1;
        }
        o = o + 1;
    }
    dx_fin(b);
    b = wadd(b, 1);
    if sx != 0 {
        dx_ok(v2sx_map() == 0, 41);
    }
    // the reader, forked over the filled state
    let slot = v2e_reserve();
    dx_ok(slot != 0, 40);
    flush();
    let ppid = v2wd_getpid();
    let pid = v2wd_fork();
    if pid == 0 {
        return rc_reader(slot, ppid, kind);
    }
    let ad0 = v2m_stat(1);
    let i = 0;
    while i < blocks && i < 100000 fuel 100000 {
        let a1 = v2m_stat(1);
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
        dx_fin(b);
        b = wadd(b, 1);
        if v2m_stat(1) != a1 && sx != 0 {
            if sx == 1 || (v2m_stat(1) % 2) == 0 {
                v2sx_publish(v2e_min(v2_gen));
            } else {
                // skipped: handled, no bank
                v2sx_hw(528, wadd(v2_gen, 1));
            }
        }
        if v2m_stat(1) != a1 {
            // the reader moves to this generation before the next block
            let w = 0;
            while w < 6000 && rc_shr(8) != wadd(v2_gen, 1) && rc_shr(16) == 0 fuel 6000 {
                v2wd_nap(500);
                w = w + 1;
            }
        }
        i = i + 1;
    }
    let ad = wsub(v2m_stat(1), ad0);
    rc_shw(0, 1);
    let st = v2wd_wait(pid, 0);
    v2e_release(slot);
    dx_ok(v2w_close() == 0, 32);
    let w2 = bufaddr(rc_words2);
    rc_word(w2, 0);
    put_num(ad);
    rc_word(w2, 1);
    put_num(v2m_stat(5));
    rc_word(w2, 2);
    put_num(v2m_stat(21));
    rc_word(w2, 3);
    put_num(v2m_stat(11));
    rc_word(w2, 4);
    put_num(st);
    rc_word(w2, 5);
    put_num(dx_fail);
    put(10);
    flush();
    if dx_fail != 0 || st != 0 {
        return 1;
    }
    return 0;
}

unitless rc_shr.off "a byte offset into the shared words (RC_SHB), not a quantity";
unitless rc_shw.off "a byte offset into the shared words (RC_SHB), not a quantity";
