// pf_bench: the compact page format prototype (store/pages.tl) over a bloat
// dump, before any engine swap. Per owner, in hashed-address order: the
// dump's pairs for it (zero values skipped and of a repeated slot the
// larger value kept, as eng's bulk import does) are
// hashed and radix-sorted by hashed slot (the same sorted stream eng's bulk
// loader feeds kv), then encoded to FS pages in both prefix modes (0: shared
// with the previous key; 1: with the page's first key, bisected), to FP
// pages (raw slot keys) and to TP pages (branch nodes only). Every FS and FP
// page is decoded and compared with its input; sampled slots are looked up
// through the page index; the storage root is built from the sorted stream
// and rebuilt again from the TP pages and the decoded FS entries, and both
// must agree. The accounts (nonce 0, no balance, empty code, as eng_bench's
// dump import) go to FA pages and the account trie the same way; the state
// root must equal ROOT when given (eng.tl's root of the same dump).
//
//   pf_bench DUMP [PSZ] [ROOT_HEX]
// Last line: pf_bench ... ok=1; exit 0 iff ok.

var pb_words: [u8; 1024] = "pf_bench|psz|slots|owners|dups|fs0_pages|fs0_used|fs1_pages|fs1_used|fp_pages|fp_used|tp_pages|tp_used|tp_nodes|fa_pages|fa_used|atp_pages|index_bytes|hash_ms|sort_ms|enc0_ms|dec0_ms|enc1_ms|dec1_ms|fp_ms|trie_ms|verify_ms|lookups|lookup_ms|misses|fail|root_match|ok|peak_rss_mib|state_root|pf_owner|slots_o|zero_skipped|";
var pb_arg: [u8; 4096];
var pb_ts: [u8; 16];
var pb_st: [u8; 256];
var pb_rng: [u8; 8];
var pb_exp: [u8; 32];
var pb_sroot: [u8; 32];
var pb_sroot2: [u8; 32];
var pb_zero: [u8; 32];
var pb_rss: [u8; 256];

const PB_MAXB = 4096;
const PB_CHUNK = 4194304;
var pb_baddr: u64;   // PB_MAXB x 20
var pb_boff: [u64; 4096];
var pb_bn: [u64; 4096];
@capacity(PB_MAXB, fatal) var pb_nb: u64;
var pb_oaddr: u64;   // owners x 20
var pb_ohash: u64;   // owners x 32
var pb_ord: [u64; 4096];
@capacity(PB_MAXB, fatal) var pb_no: u64;
var pb_fd: u64;
var pb_buf: u64;

var pb_v: [u64; 40];

fn pb_word(k: u64) -> u64 {
    let i = 0;
    let w = 0;
    while i < 1024 fuel 1024 {
        let c = pb_words[i];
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

fn pb_kv(k: u64, v: u64) -> u64 {
    mv_put(' ');
    pb_word(k);
    mv_put('=');
    mv_num(v);
    return 0;
}

fn pb_us() -> u64 {
    syscall6(228, 1, bufaddr(pb_ts), 0, 0, 0, 0);
    let p = bufaddr(pb_ts);
    return load64(p) * 1000000 + load64(p + 8) / 1000;
}

fn pb_argnum(i: u64, dflt: u64) -> u64 {
    if argc() <= i {
        return dflt;
    }
    let l = argv(i, pb_arg, 0, 64);
    let v = 0;
    let j = 0;
    while j < l fuel 64 {
        v = v * 10 + (pb_arg[j] - '0');
        j = j + 1;
    }
    return v;
}

fn pb_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn pb_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn pb_cmp(a: u64, b: u64, n: u64) -> u64 {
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

fn pb_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn pb_fail(code: u64) -> u64 {
    pb_v[30] = pb_v[30] + 1;
    if pb_v[30] < 10 {
        pb_word(30);
        mv_put('=');
        mv_num(code);
        mv_put('\n');
        mv_flush();
    }
    return 0;
}

fn pb_read(off: u64, dst: u64, n: u64) -> u64 {
    syscall6(8, pb_fd, off, 0, 0, 0, 0);
    let got = 0;
    while got < n fuel 1099511627776 {
        let r = syscall6(0, pb_fd, dst + got, n - got, 0, 0, 0);
        if r == 0 || r > n {
            return got;
        }
        got = got + r;
    }
    return got;
}

// Scan the dump's block headers.
fn pb_scan() -> u64 {
    let size = load64(bufaddr(pb_st) + 48);
    let off = 0;
    let h = pb_buf;
    while off < size fuel 1099511627776 {
        if pb_read(off, h, 40) != 40 {
            return 0;
        }
        if load8(h) != 'T' || load8(h + 9) != 1 || load8(h + 8) != 0 {
            return 0;
        }
        pb_cp(pb_baddr + pb_nb * 20, h + 12, 20);
        let pairs = pb_be64(h + 32);
        if pb_nb >= PB_MAXB {
            exit(5);
        }
        pb_boff[pb_nb] = off + 40;
        pb_bn[pb_nb] = pairs;
        pb_nb = pb_nb + 1;
        off = off + 40 + pairs * 64;
    }
    // owners: unique addresses, by hashed address
    let b = 0;
    while b < pb_nb fuel 4096 {
        let a = pb_baddr + b * 20;
        let seen = 0;
        let o = 0;
        while o < pb_no fuel 4096 {
            if pb_eq(pb_oaddr + o * 20, a, 20) == 1 {
                seen = 1;
            }
            o = o + 1;
        }
        if seen == 0 {
            pb_cp(pb_oaddr + pb_no * 20, a, 20);
            st_keccak256(a, 20, pb_ohash + pb_no * 32);
            if pb_no >= PB_MAXB {
                exit(5);
            }
            pb_ord[pb_no] = pb_no;
            pb_no = pb_no + 1;
        }
        b = b + 1;
    }
    let i = 1;
    while i < pb_no fuel 4096 {
        let x = pb_ord[i];
        let j = i;
        while j > 0 && pb_cmp(pb_ohash + pb_ord[j - 1] * 32, pb_ohash + x * 32, 32) == 2 fuel 4096 {
            pb_ord[j] = pb_ord[j - 1];
            j = j - 1;
        }
        pb_ord[j] = x;
        i = i + 1;
    }
    return pb_nb;
}

var pb_cnt: u64;   // 65536 words

// LSD radix sort of n (key, idx) word pairs at k by key, 16 bits a pass, t
// the scratch: where the sorted pairs are (k after 4 passes).
fn pb_radix(k: u64, t: u64, n: u64) -> u64 {
    let src = k;
    let dst = t;
    let pass = 0;
    while pass < 4 fuel 4 {
        let sh = 16 * pass;
        let i = 0;
        while i < 65536 fuel 65536 {
            store64(pb_cnt + i * 8, 0);
            i = i + 1;
        }
        i = 0;
        while i < n fuel 1099511627776 {
            let d = (load64(src + i * 16) >> sh) & 65535;
            store64(pb_cnt + d * 8, load64(pb_cnt + d * 8) + 1);
            i = i + 1;
        }
        let s = 0;
        i = 0;
        while i < 65536 fuel 65536 {
            let c = load64(pb_cnt + i * 8);
            store64(pb_cnt + i * 8, s);
            s = s + c;
            i = i + 1;
        }
        i = 0;
        while i < n fuel 1099511627776 {
            let e = src + i * 16;
            let d = (load64(e) >> sh) & 65535;
            let p = load64(pb_cnt + d * 8);
            store64(pb_cnt + d * 8, p + 1);
            store64(dst + p * 16, load64(e));
            store64(dst + p * 16 + 8, load64(e + 8));
            i = i + 1;
        }
        let x = src;
        src = dst;
        dst = x;
        pass = pass + 1;
    }
    return src;
}

// Regions, sized for the largest owner (pb_max slots).
var pb_max: u64;
var pb_R: u64;    // raw records: hslot | value | raw (96 B)
var pb_K: u64;    // (key, idx) pairs
var pb_T: u64;
var pb_S: u64;    // sorted, unique records (96 B)
var pb_PG: u64;   // pages
var pb_pgcap: u64;
var pb_TB: u64;   // TP stream
var pb_tbcap: u64;
var pb_IX: u64;
var pb_ixcap: u64;
var pb_A: u64;    // account records
var pb_AD: u64;   // decoded account records
var pb_psz: u64;

// Load owner o's pairs to pb_R (non-zero values): the count.
fn pb_load(o: u64) -> u64 {
    let n = 0;
    let b = 0;
    while b < pb_nb fuel 4096 {
        if pb_eq(pb_baddr + b * 20, pb_oaddr + o * 20, 20) == 1 {
            let left = pb_bn[b];
            let off = pb_boff[b];
            while left > 0 fuel 1099511627776 {
                let m = left;
                if m > PB_CHUNK / 64 {
                    m = PB_CHUNK / 64;
                }
                if pb_read(off, pb_buf, m * 64) != m * 64 {
                    pb_fail(1);
                    return n;
                }
                let i = 0;
                while i < m fuel 1099511627776 {
                    let e = pb_buf + i * 64;
                    if pb_eq(e + 32, bufaddr(pb_zero), 32) == 1 {
                        pb_v[37] = pb_v[37] + 1;
                    } else {
                        let r = pb_R + n * 96;
                        pb_cp(r + 32, e + 32, 32);
                        pb_cp(r + 64, e, 32);
                        n = n + 1;
                    }
                    i = i + 1;
                }
                left = left - m;
                off = off + m * 64;
            }
        }
        b = b + 1;
    }
    return n;
}

// Owner o: everything above; its account record to pb_A slot ai.
fn pb_owner(o: u64, ai: u64) -> u64 {
    let psz = pb_psz;
    let t0 = pb_us();
    let n = pb_load(o);
    let i = 0;
    while i < n fuel 1099511627776 {
        let r = pb_R + i * 96;
        st_keccak256(r + 64, 32, r);
        store64(pb_K + i * 16, pb_be64(r));
        store64(pb_K + i * 16 + 8, i);
        i = i + 1;
    }
    let t1 = pb_us();
    pb_v[18] = pb_v[18] + (t1 - t0) / 1000;
    let srt = pb_radix(pb_K, pb_T, n);
    // to pb_S in order; equal 8-byte keys sorted fully (stable), an equal
    // hashed slot keeps the last pair (the dump's later write)
    let m = 0;
    i = 0;
    while i < n fuel 1099511627776 {
        let r = pb_R + load64(srt + i * 16 + 8) * 96;
        pb_cp(pb_S + m * 96, r, 96);
        let j = m;
        let dup = 0;
        while j > 0 && load64(srt + i * 16) == pb_be64(pb_S + (j - 1) * 96) fuel 1099511627776 {
            let c = pb_cmp(pb_S + (j - 1) * 96, pb_S + j * 96, 32);
            if c == 1 {
                // the larger value wins (eng's bulk import)
                if pb_cmp(pb_S + j * 96 + 32, pb_S + (j - 1) * 96 + 32, 32) == 2 {
                    pb_cp(pb_S + (j - 1) * 96, pb_S + j * 96, 96);
                }
                dup = 1;
                break;
            }
            if c == 0 {
                break;
            }
            pb_cp(pb_buf, pb_S + (j - 1) * 96, 96);
            pb_cp(pb_S + (j - 1) * 96, pb_S + j * 96, 96);
            pb_cp(pb_S + j * 96, pb_buf, 96);
            j = j - 1;
        }
        if dup == 1 {
            pb_v[4] = pb_v[4] + 1;
            // close the gap left at m (j - 1 took it); shift down
            let q = j;
            while q < m fuel 1099511627776 {
                pb_cp(pb_S + q * 96, pb_S + (q + 1) * 96, 96);
                q = q + 1;
            }
        } else {
            m = m + 1;
        }
        i = i + 1;
    }
    n = m;
    let t2 = pb_us();
    pb_v[19] = pb_v[19] + (t2 - t1) / 1000;
    pb_v[2] = pb_v[2] + n;
    let own = pb_ohash + o * 32;
    let D = pb_R;
    // FS, both modes: encode, then decode every page and compare
    let mode = 0;
    let np = 0;
    while mode < 2 fuel 2 {
        let te = pb_us();
        np = 0;
        let used = 0;
        i = 0;
        while i < n fuel 1099511627776 {
            if i == 0 {
                pf_fs_init(pb_PG, psz, own, mode);
            }
            let pg = pb_PG + np * psz;
            if pf_fs_add(pg, psz, pb_S + i * 96, pb_S + i * 96 + 32) == 0 {
                used = used + pf_used(pg, psz);
                pf_seal(pg, psz, 1);
                if mode == 1 {
                    pf_ix_put(pb_IX, pb_ixcap, np, pf_key8(own, pb_S + (i - pf_n(pg, psz)) * 96), np, pf_r32(pg, psz, 12));
                }
                np = np + 1;
                if (np + 1) * psz > pb_pgcap {
                    pb_fail(2);
                    return 0;
                }
                pg = pb_PG + np * psz;
                pf_fs_init(pg, psz, own, mode);
                if pf_fs_add(pg, psz, pb_S + i * 96, pb_S + i * 96 + 32) == 0 {
                    pb_fail(3);
                }
            }
            i = i + 1;
        }
        if n > 0 {
            let pg = pb_PG + np * psz;
            used = used + pf_used(pg, psz);
            pf_seal(pg, psz, 1);
            if mode == 1 {
                pf_ix_put(pb_IX, pb_ixcap, np, pf_key8(own, pb_S + (n - pf_n(pg, psz)) * 96), np, pf_r32(pg, psz, 12));
            }
            np = np + 1;
        }
        let td = pb_us();
        let k = 0;
        let p = 0;
        while p < np fuel 1099511627776 {
            let d = pf_fs_decode(pb_PG + p * psz, psz, D + k * 64, (n - k) * 64);
            if d == PF_BAD || d == 0 {
                pb_fail(4);
                return 0;
            }
            k = k + d;
            p = p + 1;
        }
        let tc = pb_us();
        if k != n {
            pb_fail(5);
        }
        i = 0;
        while i < n fuel 1099511627776 {
            if pb_eq(D + i * 64, pb_S + i * 96, 64) == 0 {
                pb_fail(6);
                i = n;
            }
            i = i + 1;
        }
        pb_v[5 + 2 * mode] = pb_v[5 + 2 * mode] + np;
        pb_v[6 + 2 * mode] = pb_v[6 + 2 * mode] + used;
        pb_v[20 + 2 * mode] = pb_v[20 + 2 * mode] + (td - te);
        pb_v[21 + 2 * mode] = pb_v[21 + 2 * mode] + (tc - td);
        if mode == 0 {
            // FP: raw slot keys in the same order, decoded and compared
            let tf = pb_us();
            let fp = 0;
            let fu = 0;
            i = 0;
            while i < n fuel 1099511627776 {
                if i == 0 {
                    pf_fp_init(pb_PG, psz, own, pb_S);
                }
                let pg = pb_PG + fp * psz;
                if pf_fp_add(pg, psz, pb_S + i * 96 + 64) == 0 {
                    fu = fu + pf_used(pg, psz);
                    pf_seal(pg, psz, 1);
                    fp = fp + 1;
                    pg = pb_PG + fp * psz;
                    pf_fp_init(pg, psz, own, pb_S + i * 96);
                    pf_fp_add(pg, psz, pb_S + i * 96 + 64);
                }
                i = i + 1;
            }
            if n > 0 {
                fu = fu + pf_used(pb_PG + fp * psz, psz);
                pf_seal(pb_PG + fp * psz, psz, 1);
                fp = fp + 1;
            }
            let k2 = 0;
            p = 0;
            while p < fp fuel 1099511627776 {
                let d = pf_fp_decode(pb_PG + p * psz, psz, D + k2 * 32, (n - k2) * 32 + 32);
                if d == PF_BAD {
                    pb_fail(7);
                    return 0;
                }
                k2 = k2 + d;
                p = p + 1;
            }
            i = 0;
            while i < n fuel 1099511627776 {
                if pb_eq(D + i * 32, pb_S + i * 96 + 64, 32) == 0 {
                    pb_fail(8);
                    i = n;
                }
                i = i + 1;
            }
            if k2 != n {
                pb_fail(9);
            }
            pb_v[9] = pb_v[9] + fp;
            pb_v[10] = pb_v[10] + fu;
            pb_v[24] = pb_v[24] + (pb_us() - tf);
        }
        mode = mode + 1;
    }
    // lookups through the index (mode 1 pages, still in pb_PG): 1 in 64
    // slots, and as many absent keys
    let tl = pb_us();
    let look = 0;
    i = 0;
    while i < n fuel 1099511627776 {
        let key = pb_S + i * 96;
        let p = pf_ix_find(pb_IX, pb_ixcap, np, pf_key8(own, key));
        let f = pf_fs_find(pb_PG + p * psz, psz, key, pb_buf);
        if f == 0 && p > 0 {
            p = p - 1;
            f = pf_fs_find(pb_PG + p * psz, psz, key, pb_buf);
        }
        if f != 1 || pb_eq(pb_buf, key + 32, 32) == 0 {
            pb_fail(10);
        }
        // absent: the key with its last byte bumped, unless that is present
        pb_cp(pb_buf + 64, key, 32);
        store8(pb_buf + 95, (load8(key + 31) + 1) & 255);
        let nxt = 0;
        if i + 1 < n {
            nxt = pb_eq(pb_S + (i + 1) * 96, pb_buf + 64, 32);
        }
        if nxt == 0 && load8(key + 31) != 255 {
            p = pf_ix_find(pb_IX, pb_ixcap, np, pf_key8(own, pb_buf + 64));
            if pf_fs_find(pb_PG + p * psz, psz, pb_buf + 64, pb_buf) != 0 {
                pb_fail(11);
            }
        }
        look = look + 2;
        i = i + 64;
    }
    pb_v[27] = pb_v[27] + look;
    pb_v[28] = pb_v[28] + (pb_us() - tl);
    // trie: built from the sorted stream, rebuilt from the TP pages and
    // the decoded FS entries (D, mode 1 decode above)
    let tt = pb_us();
    pf_tp_begin(psz, own, 0);
    pf_tb_root(pb_S, n * 96 + 96, 96, 0, n, pb_TB, pb_tbcap, bufaddr(pb_sroot));
    let tp = pf_tp_finish(pb_TB, pb_tbcap, 1);
    let tv = pb_us();
    let tu = 0;
    let p = 0;
    while p < tp fuel 1099511627776 {
        tu = tu + pf_used(pb_TB + p * psz, psz);
        p = p + 1;
    }
    let mis = pf_tv_root(D, n * 64 + 64, 64, 0, n, pb_TB, pb_tbcap, tp, psz, bufaddr(pb_sroot2));
    let tw = pb_us();
    if mis != 0 || pb_eq(bufaddr(pb_sroot), bufaddr(pb_sroot2), 32) == 0 {
        pb_fail(12);
        pb_v[29] = pb_v[29] + mis;
    }
    pb_v[11] = pb_v[11] + tp;
    pb_v[12] = pb_v[12] + tu;
    pb_v[13] = pb_v[13] + pf_tb_nodes;
    pb_v[25] = pb_v[25] + (tv - tt);
    pb_v[26] = pb_v[26] + (tw - tv);
    // the account record: nonce 0, no balance, empty code, the root
    let a = pb_A + ai * PF_AR;
    i = 0;
    while i < PF_AR fuel 256 {
        store8(a + i, 0);
        i = i + 1;
    }
    pb_cp(a, own, 32);
    if n > 0 {
        store8(a + 72, 2);
        pb_cp(a + 112, bufaddr(pb_sroot), 32);
    }
    pb_word(35);
    pb_kv(36, n);
    pb_kv(5, np);
    pb_kv(11, tp);
    mv_put(' ');
    mv_hexout(bufaddr(pb_sroot), 32);
    mv_put('\n');
    mv_flush();
    return n;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(2);
    }
    let l = argv(1, pb_arg, 0, 4095);
    pb_arg[l] = 0;
    pb_fd = syscall6(2, bufaddr(pb_arg), 0, 0, 0, 0, 0);
    if pb_fd > 1000000 {
        exit(3);
    }
    syscall6(5, pb_fd, bufaddr(pb_st), 0, 0, 0, 0);
    pb_psz = pb_argnum(2, 4096);
    let have = 0;
    if argc() > 3 {
        let hl = argv(3, pb_arg, 0, 64);
        if hl == 64 {
            let i = 0;
            while i < 32 fuel 32 {
                pb_exp[i] = (mv_hexv(pb_arg[2 * i]) << 4) | mv_hexv(pb_arg[2 * i + 1]);
                i = i + 1;
            }
            have = 1;
        }
    }
    arena_reserve(4026531840);
    pb_buf = arena_alloc(PB_CHUNK + 4096);
    pb_cnt = arena_alloc(65536 * 8);
    pb_baddr = arena_alloc(PB_MAXB * 20);
    pb_oaddr = arena_alloc(PB_MAXB * 20);
    pb_ohash = arena_alloc(PB_MAXB * 32);
    mpt_init();
    pf_consts();
    if pb_scan() == 0 {
        exit(4);
    }
    // the largest owner's pairs
    let o = 0;
    while o < pb_no fuel 4096 {
        let c = 0;
        let b = 0;
        while b < pb_nb fuel 4096 {
            if pb_eq(pb_baddr + b * 20, pb_oaddr + o * 20, 20) == 1 {
                c = c + pb_bn[b];
            }
            b = b + 1;
        }
        if c > pb_max {
            pb_max = c;
        }
        o = o + 1;
    }
    let mx = pb_max + 1;
    pb_R = arena_alloc(mx * 96);
    pb_K = arena_alloc(mx * 16);
    pb_T = arena_alloc(mx * 32 + 64);
    pb_S = arena_alloc(mx * 96);
    pb_pgcap = mx * 72 + 64 * pb_psz;
    pb_PG = arena_alloc(pb_pgcap);
    pb_tbcap = mx * 40 + 64 * pb_psz;
    pb_TB = arena_alloc(pb_tbcap);
    pb_ixcap = (pb_pgcap / pb_psz + 1) * 16;
    pb_IX = arena_alloc(pb_ixcap);
    pb_A = arena_alloc(pb_no * PF_AR + PF_AR);
    pb_AD = arena_alloc(pb_no * PF_AR + PF_AR);
    pb_v[3] = pb_no;
    let psz = pb_psz;
    o = 0;
    while o < pb_no fuel 4096 {
        pb_owner(pb_ord[o], o);
        o = o + 1;
    }
    // accounts: FA pages, decoded; the account trie, rebuilt
    let fa = 0;
    let fu = 0;
    let i = 0;
    while i < pb_no fuel 4096 {
        if i == 0 {
            pf_fa_init(pb_PG, psz);
        }
        if pf_fa_add(pb_PG + fa * psz, psz, pb_A + i * PF_AR) == 0 {
            fu = fu + pf_used(pb_PG + fa * psz, psz);
            pf_seal(pb_PG + fa * psz, psz, 1);
            fa = fa + 1;
            pf_fa_init(pb_PG + fa * psz, psz);
            pf_fa_add(pb_PG + fa * psz, psz, pb_A + i * PF_AR);
        }
        i = i + 1;
    }
    fu = fu + pf_used(pb_PG + fa * psz, psz);
    pf_seal(pb_PG + fa * psz, psz, 1);
    fa = fa + 1;
    let k = 0;
    let p = 0;
    while p < fa fuel 4096 {
        let d = pf_fa_decode(pb_PG + p * psz, psz, pb_AD + k * PF_AR, (pb_no - k) * PF_AR + PF_AR);
        if d == PF_BAD {
            pb_fail(13);
            p = fa;
        } else {
            k = k + d;
        }
        p = p + 1;
    }
    if k != pb_no || pb_eq(pb_AD, pb_A, pb_no * PF_AR) == 0 {
        pb_fail(14);
    }
    pb_v[14] = fa;
    pb_v[15] = fu;
    pf_tp_begin(psz, bufaddr(pb_zero), 1);
    pf_tb_root(pb_A, pb_no * PF_AR + PF_AR, PF_AR, 1, pb_no, pb_TB, pb_tbcap, bufaddr(pb_sroot));
    let atp = pf_tp_finish(pb_TB, pb_tbcap, 1);
    let mis = pf_tv_root(pb_AD, pb_no * PF_AR + PF_AR, PF_AR, 1, pb_no, pb_TB, pb_tbcap, atp, psz, bufaddr(pb_sroot2));
    if mis != 0 || pb_eq(bufaddr(pb_sroot), bufaddr(pb_sroot2), 32) == 0 {
        pb_fail(15);
    }
    pb_v[16] = atp;
    pb_v[17] = 16 * (pb_v[5] + pb_v[9] + pb_v[11] + fa + atp);
    let rm = 2;
    if have == 1 {
        rm = pb_eq(bufaddr(pb_sroot), bufaddr(pb_exp), 32);
    }
    pb_v[31] = rm;
    let ok = 0;
    if pb_v[30] == 0 && rm != 0 {
        ok = 1;
    }
    syscall6(98, 0, bufaddr(pb_rss), 0, 0, 0, 0);
    // times to ms
    i = 20;
    while i < 29 fuel 9 {
        if i != 27 {
            pb_v[i] = pb_v[i] / 1000;
        }
        i = i + 1;
    }
    pb_word(0);
    pb_kv(1, psz);
    i = 2;
    while i < 32 fuel 30 {
        pb_kv(i, pb_v[i]);
        i = i + 1;
    }
    pb_kv(37, pb_v[37]);
    pb_kv(33, load64(bufaddr(pb_rss) + 32) / 1024);
    pb_kv(32, ok);
    mv_put(' ');
    pb_word(34);
    mv_put('=');
    mv_hexout(bufaddr(pb_sroot), 32);
    mv_put('\n');
    mv_flush();
    if ok != 1 {
        exit(1);
    }
    return 0;
}
@legacy;
