// pf_test: property tests of store/pages.tl, the compact page format
// prototype. Random sorted runs (uniform, or sharing a long random prefix;
// values of every stripped length 1..32) encode to FS pages at page sizes
// 512, 4096 and 32768 in both prefix modes; every page decodes back to its
// input, a full page refused only an entry that truly did not fit, one-entry
// pages and max-length values round-trip, every key is found through the
// page index and in-page lookup and absent keys are not. FA and FP pages
// round-trip the same way. The trie builder's root equals mpt.tl's
// from-scratch root for storage and account tries, and the verifier rebuilds
// it from the TP pages and decoded leaves with no mismatch. Canaries: a
// wrong shared-prefix length (resealed), a flipped byte (not resealed), a
// short end and a flipped stored hash must each be caught.
//
//   pf_test [SEED] [ROUNDS]
// Last line: pf_test ... fail=0; exit 0 iff no check failed.

var pt_rng: [u8; 8];
var pt_words: [u8; 512] = "pf_test|checks|fail|fs_pages|fs_entries|fa_entries|fp_entries|tries|tp_pages|canaries|seed|rounds|FAIL|code|";
var pt_n_checks: u64;
var pt_n_fail: u64;
var pt_n_fs_pages: u64;
var pt_n_fs: u64;
var pt_n_fa: u64;
var pt_n_fp: u64;
var pt_n_tries: u64;
var pt_n_tp: u64;
var pt_n_canary: u64;
var pt_arg: [u8; 64];
var pt_tmp: u64;
var pt_own: u64;
var pt_dec: u64;

fn pt_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 512 fuel 512 {
        let c = pt_words[i];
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

fn pt_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    pt_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn pt_ok(c: u64, code: u64) -> u64 {
    pt_n_checks = pt_n_checks + 1;
    if c == 0 {
        pt_n_fail = pt_n_fail + 1;
        if pt_n_fail < 20 {
            pt_word(12);
            pt_kv(13, code);
            mv_put('\n');
            mv_flush();
        }
    }
    return 0;
}

fn pt_r() -> u64 {
    return kvr_next(bufaddr(pt_rng));
}

fn pt_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, pt_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (pt_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn pt_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn pt_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn pt_rand(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(d + i, pt_r() & 255);
        i = i + 1;
    }
    return 0;
}

// 0 if a < b, 1 equal, 2 greater, over n bytes.
fn pt_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

// Shell sort of n rsz-byte records by their first 32 bytes, then drop
// duplicates: the count kept.
fn pt_sort(recs: u64, n: u64, rsz: u64) -> u64 {
    let gap = 1;
    while gap < n / 3 fuel 64 {
        gap = gap * 3 + 1;
    }
    while gap > 0 fuel 64 {
        let i = gap;
        while i < n fuel 1099511627776 {
            pt_cp(pt_tmp, recs + i * rsz, rsz);
            let j = i;
            while j >= gap && pt_cmp(recs + (j - gap) * rsz, pt_tmp, 32) == 2 fuel 1099511627776 {
                pt_cp(recs + j * rsz, recs + (j - gap) * rsz, rsz);
                j = j - gap;
            }
            pt_cp(recs + j * rsz, pt_tmp, rsz);
            i = i + 1;
        }
        gap = gap / 3;
    }
    if n == 0 {
        return 0;
    }
    let k = 1;
    let i = 1;
    while i < n fuel 1099511627776 {
        if pt_cmp(recs + (k - 1) * rsz, recs + i * rsz, 32) != 1 {
            if k != i {
                pt_cp(recs + k * rsz, recs + i * rsz, rsz);
            }
            k = k + 1;
        }
        i = i + 1;
    }
    return k;
}

// n random storage records (hslot 32 | value 32 | raw 32): cl > 0 shares a
// random prefix of up to 31 bytes; vm 0 random stripped lengths 1..32, 1
// all 32 bytes long, 2 all 1 byte. Sorted and unique: the count.
fn pt_gen(recs: u64, n: u64, cl: u64, vm: u64) -> u64 {
    let pre = pt_tmp + 512;
    pt_rand(pre, 32);
    let pl = 0;
    if cl > 0 {
        pl = pt_r() % 32;
    }
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = recs + i * 96;
        pt_rand(r, 96);
        pt_cp(r, pre, pl);
        let lz = pt_r() % 32;
        if vm == 1 {
            lz = 0;
        } else if vm == 2 {
            lz = 31;
        }
        let j = 0;
        while j < lz fuel 32 {
            store8(r + 32 + j, 0);
            j = j + 1;
        }
        if load8(r + 32 + lz) == 0 {
            store8(r + 32 + lz, 1);
        }
        i = i + 1;
    }
    return pt_sort(recs, n, 96);
}

// Encode the n records to FS pages at pages (mode, psz), checking that a
// refused entry did not fit; their count.
fn pt_fs_encode(recs: u64, n: u64, psz: u64, mode: u64, pages: u64, ix: u64, ixcap: u64) -> u64 {
    let np = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let pg = pages + np * psz;
        if i == 0 {
            pf_fs_init(pg, psz, pt_own, mode);
        }
        let r = recs + i * 96;
        if pf_fs_addp(pg, psz, r, r + 32, r + 64) == 0 {
            // it did not fit: entry size against the room left
            let cn = pf_n(pg, psz);
            let sp = 0;
            if (mode & 1) == 0 {
                sp = pf_lcp(recs + (i - 1) * 96, r);
            } else {
                sp = pf_lcp(recs + (i - cn) * 96, r);
            }
            let esz = 2 + 32 - sp + 32 - pf_lz(r + 32);
            if (mode & 2) != 0 {
                esz = esz + 1 + 32 - pf_lz(r + 64);
            }
            pt_ok(pf_end(pg, psz) + esz + 2 * (cn + 1) > psz, 1);
            pt_ok(pf_used(pg, psz) <= psz, 2);
            pf_seal(pg, psz, 7);
            pf_ix_put(ix, ixcap, np, pf_key8(pt_own, recs + (i - cn) * 96), np, pf_r32(pg, psz, 12));
            np = np + 1;
            pg = pages + np * psz;
            pf_fs_init(pg, psz, pt_own, mode);
            pt_ok(pf_fs_addp(pg, psz, r, r + 32, r + 64) == 1, 3);
        }
        i = i + 1;
    }
    if n > 0 {
        let pg = pages + np * psz;
        pf_seal(pg, psz, 7);
        let cn = pf_n(pg, psz);
        pf_ix_put(ix, ixcap, np, pf_key8(pt_own, recs + (n - cn) * 96), np, pf_r32(pg, psz, 12));
        np = np + 1;
    }
    return np;
}

// Decode np FS pages to out (64-byte records) and compare with recs:
// the entries decoded.
fn pt_fs_check(recs: u64, n: u64, psz: u64, pages: u64, np: u64, out: u64, ocap: u64) -> u64 {
    let k = 0;
    let p = 0;
    while p < np fuel 1099511627776 {
        let pre = load8(pages + p * psz + 1) & PF_FS_PRE;
        let d = 0;
        if pre != 0 {
            d = pf_fs_decode_r(pages + p * psz, psz, pt_dec, 1048576, 96);
        } else {
            d = pf_fs_decode(pages + p * psz, psz, out + k * 64, ocap - k * 64);
        }
        pt_ok(d != PF_BAD && d > 0, 4);
        if d == PF_BAD {
            return k;
        }
        let j = 0;
        while j < d fuel 1099511627776 {
            let r = recs + (k + j) * 96;
            if pre != 0 {
                // the raw slot comes back too
                pt_ok(k + j < n && pt_eq(pt_dec + j * 96, r, 96) == 1, 5);
                pt_cp(out + (k + j) * 64, r, 64);
            } else {
                let e = out + (k + j) * 64;
                pt_ok(k + j < n && pt_eq(e, r, 64) == 1, 5);
            }
            j = j + 1;
        }
        k = k + d;
        p = p + 1;
    }
    pt_ok(k == n, 6);
    return k;
}

// The page key would be in: index bisect, then step back over pages whose
// first key is past it.
fn pt_fs_page(key: u64, psz: u64, pages: u64, np: u64, ix: u64, ixcap: u64) -> u64 {
    let p = pf_ix_find(ix, ixcap, np, pf_key8(pt_own, key));
    let go = 1;
    while go == 1 && p > 0 fuel 1099511627776 {
        pf_fs_decode(pages + p * psz, psz, pt_dec, 1048576);
        if pt_cmp(bufaddr(pf_df), key, 32) == 2 {
            p = p - 1;
        } else {
            go = 0;
        }
    }
    return p;
}

fn pt_fs_lookups(recs: u64, n: u64, psz: u64, pages: u64, np: u64, ix: u64, ixcap: u64) -> u64 {
    let v = pt_tmp + 768;
    let s = 0;
    while s < 64 && n > 0 fuel 64 {
        let i = pt_r() % n;
        let r = recs + i * 96;
        let p = pt_fs_page(r, psz, pages, np, ix, ixcap);
        pt_ok(pf_fs_find(pages + p * psz, psz, r, v) == 1 && pt_eq(v, r + 32, 32) == 1, 7);
        if (load8(pages + p * psz + 1) & PF_FS_PRE) != 0 {
            pt_ok(pt_eq(bufaddr(pf_dr), r + 64, 32) == 1, 9);
        }
        // absent: the key plus one in its last byte, when that is not the
        // next key
        pt_cp(pt_tmp + 800, r, 32);
        store8(pt_tmp + 831, (load8(r + 31) + 1) & 255);
        let present = 0;
        if i + 1 < n && pt_eq(recs + (i + 1) * 96, pt_tmp + 800, 32) == 1 {
            present = 1;
        }
        if present == 0 && load8(r + 31) != 255 {
            p = pt_fs_page(pt_tmp + 800, psz, pages, np, ix, ixcap);
            pt_ok(pf_fs_find(pages + p * psz, psz, pt_tmp + 800, v) == 0, 8);
        }
        s = s + 1;
    }
    return 0;
}

// FP pages of the records' raw keys, decoded back.
fn pt_fp(recs: u64, n: u64, psz: u64, pages: u64, out: u64) -> u64 {
    let np = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = recs + i * 96;
        if i == 0 {
            pf_fp_init(pages, psz, pt_own, r);
        }
        if pf_fp_add(pages + np * psz, psz, r + 64) == 0 {
            pf_seal(pages + np * psz, psz, 1);
            np = np + 1;
            pf_fp_init(pages + np * psz, psz, pt_own, r);
            pt_ok(pf_fp_add(pages + np * psz, psz, r + 64) == 1, 9);
        }
        i = i + 1;
    }
    if n > 0 {
        pf_seal(pages + np * psz, psz, 1);
        np = np + 1;
    }
    let k = 0;
    let p = 0;
    while p < np fuel 1099511627776 {
        let d = pf_fp_decode(pages + p * psz, psz, out + k * 32, (n - k) * 32 + 32 * 4096);
        pt_ok(d != PF_BAD, 10);
        if d == PF_BAD {
            return 0;
        }
        let j = 0;
        while j < d fuel 1099511627776 {
            pt_ok(k + j < n && pt_eq(out + (k + j) * 32, recs + (k + j) * 96 + 64, 32) == 1, 11);
            j = j + 1;
        }
        k = k + d;
        p = p + 1;
    }
    pt_ok(k == n, 12);
    pt_n_fp = pt_n_fp + k;
    return np;
}

// n random account records, sorted: haddr, nonce (0, small or near the
// top), balance of random stripped length, flags random.
fn pt_gen_acct(recs: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        let a = recs + i * PF_AR;
        pt_rand(a, PF_AR);
        let m = pt_r() % 3;
        let nonce = 0;
        if m == 1 {
            nonce = pt_r() % 1000;
        } else if m == 2 {
            nonce = 18446744073709551615 - (pt_r() % 3);
        }
        pf_w64(a, PF_AR, 32, nonce);
        let lz = pt_r() % 33;
        let j = 0;
        while j < lz fuel 33 {
            store8(a + 40 + j, 0);
            j = j + 1;
        }
        store8(a + 72, pt_r() % 16);
        store8(a + 73, 0);
        store8(a + 74, 0);
        store8(a + 75, 0);
        store8(a + 76, 0);
        store8(a + 77, 0);
        store8(a + 78, 0);
        store8(a + 79, 0);
        let f = 0;
        while f < 3 fuel 3 {
            if (load8(a + 72) >> f) & 1 == 0 {
                let z = 0;
                while z < 32 fuel 32 {
                    store8(a + 80 + 32 * f + z, 0);
                    z = z + 1;
                }
            }
            f = f + 1;
        }
        // the address preimage (fl & 8) and the record's zero tail
        let z2 = 0;
        while z2 < 32 fuel 32 {
            if z2 >= 20 || (load8(a + 72) & 8) == 0 {
                store8(a + 176 + z2, 0);
            }
            z2 = z2 + 1;
        }
        i = i + 1;
    }
    return pt_sort(recs, n, PF_AR);
}

fn pt_fa(recs: u64, n: u64, psz: u64, pages: u64, out: u64) -> u64 {
    let np = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        if i == 0 {
            pf_fa_init(pages, psz);
        }
        if pf_fa_add(pages + np * psz, psz, recs + i * PF_AR) == 0 {
            pf_seal(pages + np * psz, psz, 2);
            np = np + 1;
            pf_fa_init(pages + np * psz, psz);
            pt_ok(pf_fa_add(pages + np * psz, psz, recs + i * PF_AR) == 1, 13);
        }
        i = i + 1;
    }
    if n > 0 {
        pf_seal(pages + np * psz, psz, 2);
        np = np + 1;
    }
    let k = 0;
    let p = 0;
    while p < np fuel 1099511627776 {
        let d = pf_fa_decode(pages + p * psz, psz, out + k * PF_AR, (n - k) * PF_AR + PF_AR * 512);
        pt_ok(d != PF_BAD, 14);
        if d == PF_BAD {
            return 0;
        }
        let j = 0;
        while j < d fuel 1099511627776 {
            pt_ok(k + j < n && pt_eq(out + (k + j) * PF_AR, recs + (k + j) * PF_AR, PF_AR) == 1, 15);
            j = j + 1;
        }
        k = k + d;
        p = p + 1;
    }
    pt_ok(k == n, 16);
    pt_n_fa = pt_n_fa + k;
    return np;
}

// mpt.tl's root over the records: storage (kind 0, value RLP) or accounts
// (kind 1, the account list built here).
fn pt_z32(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn pt_oracle(recs: u64, n: u64, rsz: u64, kind: u64, out: u64) -> u64 {
    let m = mpt_mark();
    let v = pt_tmp + 2048;
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = recs + i * rsz;
        let w = 0;
        if kind == 0 {
            w = rlp_put_uint_be_s(v, 512, 0, r + 32, 32);
        } else {
            let pay = pt_tmp + 2600;
            let o = rlp_put_u64_s(pay, 400, 0, load64(r + 32));
            o = o + rlp_put_uint_be_s(pay, 400, o, r + 40, 32);
            store8(pay + o, 0xa0);
            if load8(r + 72) & 2 != 0 {
                pt_cp(pay + o + 1, r + 112, 32);
            } else {
                pt_cp(pay + o + 1, bufaddr(pf_root0), 32);
            }
            o = o + 33;
            store8(pay + o, 0xa0);
            if load8(r + 72) & 1 != 0 {
                pt_cp(pay + o + 1, r + 80, 32);
            } else {
                pt_cp(pay + o + 1, bufaddr(pf_code0), 32);
            }
            o = o + 33;
            // the TIP-1108 commitment item (store/state.tl st_put_ext)
            if load8(r + 72) & 4 != 0 && pt_z32(r + 144) == 0 {
                store8(pay + o, 0xa1);
                store8(pay + o + 1, 0);
                pt_cp(pay + o + 2, r + 144, 32);
                o = o + 34;
            }
            w = mpt_wrap_s(v, 512, 0, pay, o);
        }
        mpt_put(r, 32, v, w);
        i = i + 1;
    }
    mpt_root(m, out);
    mpt_truncate(m);
    return 0;
}

// Builder root vs the oracle, then the verifier over the TP pages and the
// decoded leaves lv (lsz-byte records), then a flipped stored hash.
fn pt_trie(recs: u64, n: u64, rsz: u64, kind: u64, lv: u64, lsz: u64, psz: u64, tb: u64, tcap: u64) -> u64 {
    // a TP page holds a full branch (5 + 16 * 32 bytes and the header)
    if psz < 1024 {
        psz = 4096;
    }
    let o1 = pt_tmp + 3200;
    let o2 = pt_tmp + 3232;
    let o3 = pt_tmp + 3264;
    pt_oracle(recs, n, rsz, kind, o1);
    pf_tp_begin(psz, pt_own, kind);
    pf_tb_root(recs, n * rsz + rsz, rsz, kind, n, tb, tcap, o2);
    let np = pf_tp_finish(tb, tcap, 3);
    pt_ok(pt_eq(o1, o2, 32) == 1, 17);
    let mis = pf_tv_root(lv, n * lsz + lsz, lsz, kind, n, tb, tcap, np, psz, o3);
    pt_ok(mis == 0 && pt_eq(o1, o3, 32) == 1, 18);
    pt_n_tries = pt_n_tries + 1;
    pt_n_tp = pt_n_tp + np;
    // canary: flip the first stored hash's first byte, reseal
    let p = 0;
    let done = 0;
    while p < np && done == 0 fuel 1099511627776 {
        let pg = tb + p * psz;
        let off = PF_TPH;
        let c = pf_n(pg, psz);
        let j = 0;
        while j < c && done == 0 fuel 4096 {
            let br = pf_r16(pg, psz, off + 2);
            let el = pf_r8(pg, psz, off + 4);
            let xb = (el + 1) / 2;
            if br != 0 {
                store8(pg + off + 5 + xb, load8(pg + off + 5 + xb) ^ 1);
                pf_seal(pg, psz, 3);
                let m2 = pf_tv_root(lv, n * lsz + lsz, lsz, kind, n, tb, tcap, np, psz, o3);
                pt_ok(m2 != 0, 19);
                pt_n_canary = pt_n_canary + 1;
                store8(pg + off + 5 + xb, load8(pg + off + 5 + xb) ^ 1);
                pf_seal(pg, psz, 3);
                done = 1;
            }
            off = off + 5 + xb + 32 * pf_pop16(br);
            j = j + 1;
        }
        p = p + 1;
    }
    return np;
}

// Canaries on FS page pg (at least 2 entries, mode 0): a wrong shared-prefix
// length resealed, a flipped byte, a short end.
fn pt_fs_canary(pg: u64, psz: u64, out: u64, ocap: u64, recs: u64) -> u64 {
    let n = pf_n(pg, psz);
    if n < 2 {
        return 0;
    }
    let save = pt_tmp + 4096;
    pt_cp(save, pg, psz);
    let off = pf_r16(pg, psz, psz - 4);
    let sp = load8(pg + off);
    if sp < 31 {
        store8(pg + off, sp + 1);
        pf_seal(pg, psz, 7);
        let d = pf_fs_decode(pg, psz, out, ocap);
        let caught = 0;
        if d == PF_BAD || pt_eq(out + 64, recs + 96, 64) == 0 {
            caught = 1;
        }
        pt_ok(caught, 20);
        pt_n_canary = pt_n_canary + 1;
        pt_cp(pg, save, psz);
    }
    store8(pg + PF_HDR + 3, load8(pg + PF_HDR + 3) ^ 0x40);
    pt_ok(pf_fs_decode(pg, psz, out, ocap) == PF_BAD, 21);
    pt_cp(pg, save, psz);
    pf_w16(pg, psz, 4, pf_end(pg, psz) - 1);
    pf_seal(pg, psz, 7);
    pt_ok(pf_fs_decode(pg, psz, out, ocap) == PF_BAD, 22);
    pt_n_canary = pt_n_canary + 2;
    pt_cp(pg, save, psz);
    pt_ok(pf_fs_decode(pg, psz, out, ocap) == n, 23);
    return 0;
}

var pt_psz: [u64; 3];

fn main() -> u64 {
    let seed = pt_argnum(1, 1);
    let rounds = pt_argnum(2, 6);
    arena_reserve(1610612736);
    kvr_seed(bufaddr(pt_rng), seed);
    mpt_init();
    pf_consts();
    pt_tmp = arena_alloc(65536 + 8192);
    pt_own = arena_alloc(32);
    pt_dec = arena_alloc(1048576);
    pt_rand(pt_own, 32);
    let cap = 6000;
    let recs = arena_alloc(cap * PF_AR + 4096);
    let out = arena_alloc(cap * PF_AR + 4096);
    let pages = arena_alloc(cap * 80 * 2 + 4 * 32768 + 2 * 32768 * 4);
    let ix = arena_alloc(16 * 65536);
    let tb = arena_alloc(64 * 1048576);
    pt_psz[0] = 512;
    pt_psz[1] = 4096;
    pt_psz[2] = 32768;
    let r = 0;
    while r < rounds fuel 1000000 {
        let si = 0;
        while si < 3 fuel 3 {
            let psz = pt_psz[si];
            let mode = 0;
            while mode < 4 fuel 4 {
                // sizes: empty, one, two, small, a few pages, many
                let k = 0;
                while k < 6 fuel 6 {
                    let want = 0;
                    if k == 1 {
                        want = 1;
                    } else if k == 2 {
                        want = 2;
                    } else if k == 3 {
                        want = 3 + pt_r() % 20;
                    } else if k == 4 {
                        want = 100 + pt_r() % 400;
                    } else if k == 5 {
                        want = 2000 + pt_r() % 3000;
                    }
                    let n = pt_gen(recs, want, pt_r() % 2, (r + k) % 3);
                    let np = pt_fs_encode(recs, n, psz, mode, pages, ix, 16 * 65536);
                    pt_n_fs_pages = pt_n_fs_pages + np;
                    pt_n_fs = pt_n_fs + pt_fs_check(recs, n, psz, pages, np, out, cap * PF_AR);
                    pt_fs_lookups(recs, n, psz, pages, np, ix, 16 * 65536);
                    if mode == 0 && np > 0 {
                        pt_fs_canary(pages, psz, out, cap * PF_AR, recs);
                    }
                    if mode == 0 {
                        pt_fp(recs, n, psz, pages, out);
                    }
                    if mode == 1 && si == r % 3 {
                        // decoded leaves for the verifier: the FS round trip
                        pt_fs_check(recs, n, psz, pages, np, out, cap * PF_AR);
                        pt_trie(recs, n, 96, 0, out, 64, psz, tb, 64 * 1048576);
                    }
                    k = k + 1;
                }
                mode = mode + 1;
            }
            // accounts
            let na = pt_gen_acct(recs, pt_r() % 300 + (si % 2));
            pt_fa(recs, na, psz, pages, out);
            if si == r % 3 {
                pt_trie(recs, na, PF_AR, 1, out, PF_AR, psz, tb, 64 * 1048576);
            }
            si = si + 1;
        }
        r = r + 1;
    }
    // one-entry pages: seal after each single max-length entry and decode
    let n1 = pt_gen(recs, 50, 0, 1);
    let i = 0;
    while i < n1 fuel 64 {
        pf_fs_init(pages, 512, pt_own, i % 2);
        pt_ok(pf_fs_add(pages, 512, recs + i * 96, recs + i * 96 + 32) == 1, 24);
        pf_seal(pages, 512, 9);
        pt_ok(pf_fs_decode(pages, 512, out, 4096) == 1 && pt_eq(out, recs + i * 96, 64) == 1, 25);
        pt_ok(pf_used(pages, 512) == PF_HDR + 2 + 66, 26);
        i = i + 1;
    }
    // a full 512-byte page of max-length entries (66 bytes and a 2-byte
    // directory slot each, 464 bytes after the header): 6 fit, the 7th not
    pf_fs_init(pages, 512, pt_own, 0);
    i = 0;
    let added = 0;
    while i < 8 fuel 8 {
        // keys differing in byte 0: no shared prefix
        pt_rand(recs + i * 96 + 1, 31);
        store8(recs + i * 96, i * 16);
        added = added + pf_fs_add(pages, 512, recs + i * 96, recs + i * 96 + 32);
        i = i + 1;
    }
    pt_ok(added == 6, 27);
    pt_word(0);
    pt_kv(1, pt_n_checks);
    pt_kv(2, pt_n_fail);
    pt_kv(3, pt_n_fs_pages);
    pt_kv(4, pt_n_fs);
    pt_kv(5, pt_n_fa);
    pt_kv(6, pt_n_fp);
    pt_kv(7, pt_n_tries);
    pt_kv(8, pt_n_tp);
    pt_kv(9, pt_n_canary);
    pt_kv(10, seed);
    pt_kv(11, rounds);
    mv_put('\n');
    mv_flush();
    if pt_n_fail != 0 {
        exit(1);
    }
    return 0;
}
@legacy;
