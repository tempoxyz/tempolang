// Snapshots of the full-state follower (node lane): the whole committed
// state of node/state_full.tl (tl-store's state.tl tables) plus what
// node/import.tl needs to take the snapshot's block as the parent of the
// next one and node/fin.tl's identities and last verified round, in one
// binary file, loaded back instead of the genesis. Build after node/fin.tl,
// node/import.tl and node/follow.tl, with STATE_FILES=full
// (scripts/node-follow/build.sh links node/snap_stub.tl otherwise).
//
//   snap_get_path(load)  the path token of the current input line: the
//       file snap_write writes (load 0) or snap_load reads (load 1)
//   snap_write(epoch_len)  the state as of the last committed block
//       (imp_p_*: its number, hash, state root, timestamp, gas, base fee,
//       blob fields) to <path>.tmp, fsync, then rename to <path> (atomic).
//       Prints "snapshot <number> bytes= accounts= slots= codes= us=
//       root=".
//       0 written, 1 failed (prints write_fail).
//   snap_load()  reads <path> into the empty state (before any block):
//       accounts, nonzero slots and code through st_load_*, the parent
//       fields, the fin state; rebuilds every trie and checks the state
//       root against the snapshot's header root. Prints "snapshot_load
//       <number> accounts= slots= codes= bytes= us= root=
//       snapshot_root=ok|bad".
//       0 ok (imp_have_parent = 1), 1 bad (root, code hash, chain, magic,
//       a truncated file or full slabs).
//
// File, little-endian u64 words:
//   header (SN_HDR bytes): magic "TLSNAP02" ("TLSNAP01" still loads:
//     accounts without the commitment), chain, number, timestamp ms,
//     gas limit, gas used, base fee, excess blob gas, blob gas used, epoch
//     length, accounts, slots, codes, fin seen, fin round epoch, fin round
//     view, fin next slot, fin valid[8], fin epoch[8], block hash (32),
//     state root (32), fin identities (8 x 96)
//   accounts (existing ones): address (32, zero padded), nonce, balance
//     (32), code hash (32), TIP-1108 config commitment (32, zero when
//     none), slot count; then its nonzero slots: slot (32), value (32)
//   codes (every code entry): hash (32), length, bytes (padded to 8)
//   trailer: magic "TLSNAPEN", total bytes before it
// Account and slot trie keys are re-hashed on load (not stored), so the
// root check covers addresses and slots too; code is checked against its
// hash.

// Checked: the buffers are span globals of constant size (sn_init); every
// read of a state record goes through store/state.tl's 0-or-span readers
// (st_arec, st_srec, st_crec, st_cdata, st_trk_w, st_img_reg), every
// offset into a buffer, a loaded file or a record batch through mpt_sl;
// the file syscalls the checker does not allow go through sn_sys, sn_fdop
// and sn_map below.

const SN_HDR = 1096;
const SN_BUF = 67108864;
const SN_ACC = 144;
const SN_ACC1 = 112;   // TLSNAP01: no commitment
const SN_PATH = 4096;  // a path buffer: NUL-terminated, at most 4005 bytes used

var sn_ready: u64;
const SN_KB = 4096;    // slot keys hashed per keccak256_many call on load
const SN_KW = 32768;   // 8 * SN_KB: the key word arrays
const SN_KO = 131072;  // 32 * SN_KB: the hashed keys
var sn_ksrc: u64;
var sn_klen: u64;
var sn_kdst: u64;
var sn_kout: u64;
var sn_kcell: u64;      // the slots' table cells (st_stab), read ahead
var sn_touch: u64;     // the read-ahead loads xored, kept so they stay
var sn_buf: u64;       // write buffer
var sn_n: u64;
var sn_fd: u64;
var sn_err: u64;
var sn_total: u64;
var sn_path: u64;      // arena 4096: NUL-terminated path
var sn_tmp: u64;       // arena 4096: path.tmp
var sn_lpath: u64;     // arena 4096: the snapshot to load
var sn_scr: u64;       // arena 256
var sn_stat: u64;      // arena 256: struct stat
var sn_epoch_len: u64; // from the last snap_load
var sn_par: u64;       // the U line's workers: tries built in that many processes
var sn_split: u64;     // and its split size (0: the default)
var sn_w: [u8; 160] = "snapshot snapshot_load bytes accounts slots codes us snapshot_root ok bad write_fail read_fail root yoff trie_us workers image image_fail ";
var sn_keep: u64;      // P's keep flag: each snapshot to <path>.<number> (2: deltas)
var sn_plen: u64;      // the length of P's path
var sn_yoff: u64;      // a Y file's offset after the last block, plus 1 (0: none)
var sn_cna: u64;       // the accounts, slots and codes the last snapshot body wrote
var sn_cns: u64;
var sn_cnc: u64;

@total fn sn_init() -> u64 {
    if sn_ready == 1 {
        return 0;
    }
    sn_ksrc = nd_mmap(SN_KW);
    sn_klen = nd_mmap(SN_KW);
    sn_kdst = nd_mmap(SN_KW);
    sn_kout = nd_mmap(SN_KO);
    sn_kcell = nd_mmap(SN_KW);
    sn_buf = nd_mmap(SN_BUF);
    sn_path = nd_alloc(SN_PATH);
    sn_tmp = nd_alloc(SN_PATH);
    sn_lpath = nd_alloc(SN_PATH);
    sn_scr = nd_alloc(256);
    sn_stat = nd_alloc(256);
    sn_ready = 1;
    return 0;
}

// The buffers as spans (halt before sn_init).
@total @span(return, SN_BUF) fn sn_b() -> u64 {
    if sn_buf == 0 {
        exit(89);
    }
    return sn_buf;
}
@total @span(return, 256) fn sn_s() -> u64 {
    if sn_scr == 0 {
        exit(89);
    }
    return sn_scr;
}
@total @span(return, SN_PATH) fn sn_pp() -> u64 {
    if sn_path == 0 {
        exit(89);
    }
    return sn_path;
}
@total @span(return, SN_PATH) fn sn_tp() -> u64 {
    if sn_tmp == 0 {
        exit(89);
    }
    return sn_tmp;
}
@total @span(return, SN_PATH) fn sn_lp() -> u64 {
    if sn_lpath == 0 {
        exit(89);
    }
    return sn_lpath;
}

// 1 when the n-byte span p holds a NUL.
@total @span(p, n) fn sn_nul(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4096 {
        if load8(p + i) == 0 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// The file syscalls the checker does not allow, on spans the caller
// proves: open(2) (nr 2: path p, flags a, mode 0644) and rename(2) (nr 82:
// p to q) of NUL-terminated paths, fstat(2) (nr 5, n >= 144 bytes at p),
// pread(2) and pwrite(2) (nr 17, 18: n bytes at p, file offset a).
@trusted("syscall6 of nr 2 (open p, flags a, 0644), 82 (rename p to q), 5 (fstat into p) or 17/18 (pread/pwrite of the n bytes at p at offset a), else -1 (EPERM): p and q are n-byte spans the caller proves, open and rename only when each holds a NUL (sn_nul), fstat only when n >= 144") @span(p, n, q, n) fn sn_sys(nr: u64, fd: u64, p: u64, n: u64, a: u64, q: u64) -> u64 {
    if nr == 2 || nr == 82 {
        if sn_nul(p, n) == 0 || sn_nul(q, n) == 0 {
            return wsub(0, 1);
        }
        if nr == 2 {
            return syscall6(2, p, a, 420, 0, 0, 0);
        }
        return syscall6(82, p, q, 0, 0, 0, 0);
    }
    if nr == 5 && n >= 144 {
        return syscall6(5, fd, p, 0, 0, 0, 0);
    }
    if nr == 17 || nr == 18 {
        return syscall6(nr, fd, p, n, a, 0, 0);
    }
    return wsub(0, 1);
}

// The file mapping sn_read made (sn_lmap) and the calls on file
// descriptors that touch no memory: lseek(2) (nr 8: offset a, whence b),
// fsync(2) (74), ftruncate(2) (77: length a); nr 11 unmaps sn_lmap.
var sn_lmap: u64;
var sn_lmlen: u64;
@trusted("syscall6 of nr 8 (lseek fd to a, whence b), 74 (fsync fd) or 77 (ftruncate fd to a), which read or write no memory; nr 11 munmaps the mapping sn_map or sn_read made (sn_lmap, sn_lmlen; nothing else reads it after the load that made it: snap_load and snap_load_delta call it last); else -1") fn sn_fdop(nr: u64, fd: u64, a: u64, b: u64) -> u64 {
    if nr == 8 || nr == 74 || nr == 77 {
        return syscall6(nr, fd, a, b, 0, 0, 0);
    }
    if nr == 11 && sn_lmap != 0 {
        syscall6(11, sn_lmap, sn_lmlen, 0, 0, 0, 0);
        sn_lmap = 0;
        sn_lmlen = 0;
        return 0;
    }
    return wsub(0, 1);
}

// The first len bytes of file fd mapped: private and populated, read only
// (at 0: anywhere, kept as sn_lmap for sn_fdop 11), or private and
// writable over the len bytes at at (MAP_FIXED, file offset off, at a
// span the caller proves); 0 when mmap fails.
@trusted("mmap(2) of len bytes of fd: at 0 PROT_READ MAP_PRIVATE | MAP_POPULATE anywhere (the result maps len readable bytes, recorded for sn_fdop 11), else MAP_PRIVATE | MAP_FIXED read-write over at, a len-byte span the caller proves (replacing memory it already owns with the file's bytes); 0 when it fails") @span(at, len, return, len) fn sn_map(fd: u64, len: u64, at: u64, off: u64) -> u64 {
    if at == 0 {
        let h = syscall6(9, 0, len, 1, 0x8002, fd, 0);
        if slt(h, 0) == 1 || len == 0 {
            return 0;
        }
        sn_lmap = h;
        sn_lmlen = len;
        return h;
    }
    if syscall6(9, at, len, 3, 0x12, fd, off) != at {
        return 0;
    }
    return at;
}

@total fn sn_word(k: u64) -> u64 {
    let i = 0;
    while k > 0 && i < 160 fuel 160 {   // k is always below the word count
        if sn_w[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while i < 160 && sn_w[i] != ' ' fuel 160 {
        put(sn_w[i]);
        i = i + 1;
    }
    return 0;
}

// " root=0x<32 bytes at p>"
@span(p, 32) fn sn_root(p: u64) -> u64 {
    put(' ');
    sn_word(12);
    put('=');
    put('0');
    put('x');
    let i = 0;
    while i < 32 fuel 32 {
        let b = load8(p + i);
        let d = b / 16;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
        d = b % 16;
        if d < 10 {
            put('0' + d);
        } else {
            put('a' + d - 10);
        }
        i = i + 1;
    }
    return 0;
}

@total fn sn_kv(k: u64, v: u64) -> u64 {
    put(' ');
    sn_word(k);
    put('=');
    put_num(v);
    return 0;
}

// The path token of the current input line: the snapshot to write
// (load 0: sn_path, and <path>.tmp in sn_tmp) or to load (load 1:
// sn_lpath); its length.
fn snap_get_path(load: u64) -> u64 {
    sn_init();
    skip_sp();
    let lp = sn_lp();
    let pp = sn_pp();
    let tp = sn_tp();
    let n = 0;
    while ip < in_len && ip < IN_CAP && inb[ip] != ' ' && inb[ip] != '\n' && inb[ip] != '\r' && n < 4000 fuel 4096 {
        if load == 1 {
            store8(lp + n, inb[ip]);
        } else {
            store8(pp + n, inb[ip]);
            store8(tp + n, inb[ip]);
        }
        ip = ip + 1;
        n = n + 1;
    }
    if load == 1 {
        store8(lp + n, 0);
        return n;
    }
    store8(pp + n, 0);
    sn_plen = n;
    store8(tp + n, '.');
    store8(tp + n + 1, 't');
    store8(tp + n + 2, 'm');
    store8(tp + n + 3, 'p');
    store8(tp + n + 4, 0);
    return n;
}

fn sn_flush() -> u64 {
    let b = sn_b();
    let n = sn_n;
    if n > SN_BUF {
        exit(89);
    }
    let k = 0;
    while k < n fuel 1073741824 {
        let r = syscall6(1, sn_fd, mpt_sl(b, SN_BUF, k, n - k), n - k, 0, 0, 0);
        if slt(r, 0) == 1 || r == 0 {
            if r != wsub(0, 4) {
                sn_err = 1;
                sn_n = 0;
                return 0;
            }
        } else if r > n - k {
            k = n;
        } else {
            k = k + r;
        }
    }
    sn_total = wadd(sn_total, n);
    sn_n = 0;
    return 0;
}

// Room for n more bytes in sn_buf (flushing it): the offset they go at,
// with offset + n <= SN_BUF.
fn sn_room(n: u64) -> u64 {
    if n > SN_BUF {
        exit(89);
    }
    let u = sn_n;
    if u > SN_BUF {                     // sn_n + n > SN_BUF
        sn_flush();
    } else if n > SN_BUF - u {
        sn_flush();
    }
    return sn_n;
}

fn sn_u64(v: u64) -> u64 {
    let o = sn_room(8);
    store64(mpt_sl(sn_b(), SN_BUF, o, 8), v);
    sn_n = wadd(o, 8);
    return 0;
}

@span(p, 32) fn sn_b32(p: u64) -> u64 {
    let o = sn_room(32);
    st_cp32(mpt_sl(sn_b(), SN_BUF, o, 32), p);
    sn_n = wadd(o, 32);
    return 0;
}

// n bytes at p, padded with zeros to a multiple of 8.
@span(p, n) fn sn_bytes(p: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 1099511627776 {
        let c = n - k;
        if c > SN_BUF / 2 {
            c = SN_BUF / 2;
        }
        let o = sn_room(c + 8);
        rlp_copy_from(sn_b(), SN_BUF, o, p, n, k, c);
        sn_n = o + c;
        k = k + c;
    }
    // the room asked for above holds 8 bytes past the copy
    let o = sn_room(8);
    store64(mpt_sl(sn_b(), SN_BUF, o, 8), 0);
    sn_n = wadd(o, 7) / 8 * 8;
    return 0;
}

// Account a's record (st_arec), halting past the slab: i < st_an.
@span(return, ST_A_SIZE) fn sn_acct(i: u64) -> u64 {
    let a = st_arec(wadd(st_aslab, wmul(ST_A_SIZE, i)));
    if a == 0 {
        exit(89);
    }
    return a;
}

// Slot record s of a list (st_srec), halting when s is not one.
@span(return, ST_S_SIZE) fn sn_slot(s: u64) -> u64 {
    let r = st_srec(s);
    if r == 0 {
        exit(89);
    }
    return r;
}

// Code record i (st_crec), halting past the slab: i < st_cn.
@span(return, ST_C_SIZE) fn sn_code(i: u64) -> u64 {
    let e = st_crec(wadd(st_cslab, wmul(ST_C_SIZE, i)));
    if e == 0 {
        exit(89);
    }
    return e;
}

// Code record e's bytes and length into a snapshot body.
@span(e, ST_C_SIZE) fn sn_code_out(e: u64) -> u64 {
    let n = load64(e + 40);
    let d = st_cdata(e, n);
    if d == 0 {
        exit(89);
    }
    sn_b32(e);
    sn_u64(n);
    sn_bytes(d, n);
    return 0;
}

@span(a, ST_A_SIZE) fn sn_nslots(a: u64) -> u64 {
    let c = 0;
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        let r = sn_slot(s);
        if st_is_zero32(r + ST_S_VAL) == 0 {
            c = c + 1;
        }
        s = load64(r + ST_S_NEXT);
    }
    return c;
}

// "TLSNAP01" (last 0) or "TLSNAPEN" (last 1) at p.
@total @span(p, 8) fn sn_magic(p: u64, last: u64) -> u64 {
    store8(p, 'T');
    store8(p + 1, 'L');
    store8(p + 2, 'S');
    store8(p + 3, 'N');
    store8(p + 4, 'A');
    store8(p + 5, 'P');
    if last == 0 {
        store8(p + 6, '0');
        store8(p + 7, '2');
    } else if last == 2 {
        store8(p + 6, '0');
        store8(p + 7, '1');
    } else if last == 3 {
        store8(p + 6, 'D');
        store8(p + 7, '1');
    } else {
        store8(p + 6, 'E');
        store8(p + 7, 'N');
    }
    return 0;
}

// P's keep flag: sn_path and sn_tmp become <path>.<number> and
// <path>.<number>.tmp for the block being snapshotted (imp_p_number).
fn sn_kept_path() -> u64 {
    let d = sn_s() + 128;
    let pp = sn_pp();
    let tp = sn_tp();
    let v = imp_p_number;
    let k = 0;
    while (k == 0 || v > 0) && k < 24 fuel 24 {
        store8(d + k, '0' + v % 10);
        v = v / 10;
        k = k + 1;
    }
    let n = sn_plen;
    if n > 4000 {
        exit(89);
    }
    store8(pp + n, '.');
    n = n + 1;
    while k > 0 && n < 4030 fuel 24 {
        k = k - 1;
        store8(pp + n, load8(d + k));
        n = n + 1;
    }
    rlp_copy_from(tp, SN_PATH, 0, pp, SN_PATH, 0, n);
    store8(pp + n, 0);
    store8(tp + n, '.');
    store8(tp + n + 1, 't');
    store8(tp + n + 2, 'm');
    store8(tp + n + 3, 'p');
    store8(tp + n + 4, 0);
    return 0;
}

// The header (sn_buf, before any body) of a snapshot (kind 0) or delta
// (kind 3) of the last committed block.
fn sn_header(epoch_len: u64, na: u64, ns: u64, nc: u64, kind: u64) -> u64 {
    let h = sn_b();
    if imp_p_hash == 0 || imp_p_state_root == 0 || nfin_ids == 0 {
        exit(89);
    }
    let i = 0;
    while i < SN_HDR fuel SN_HDR {
        store64(h + i, 0);
        i = i + 8;
    }
    sn_magic(h, kind);
    store64(h + 8, imp_chain);
    store64(h + 16, imp_p_number);
    store64(h + 24, imp_p_ms);
    store64(h + 32, imp_p_gas_limit);
    store64(h + 40, imp_p_gas_used);
    store64(h + 48, imp_p_base_fee);
    store64(h + 56, imp_p_excess);
    store64(h + 64, imp_p_blob_used);
    store64(h + 72, epoch_len);
    store64(h + 80, na);
    store64(h + 88, ns);
    store64(h + 96, nc);
    store64(h + 104, nfin_seen);
    store64(h + 112, nfin_r_epoch);
    store64(h + 120, nfin_r_view);
    store64(h + 128, nfin_next);
    i = 0;
    while i < NFIN_SLOTS fuel NFIN_SLOTS {
        store64(h + 136 + 8 * i, nfin_valid[i]);
        store64(h + 200 + 8 * i, nfin_ep[i]);
        i = i + 1;
    }
    st_cp32(h + 264, imp_p_hash);
    st_cp32(h + 296, imp_p_state_root);
    rlp_copy(h + 328, nfin_ids, 96 * NFIN_SLOTS);
    return 0;
}

fn sn_full_body(epoch_len: u64) -> u64 {
    let na = 0;
    let ns = 0;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let a = sn_acct(i);
        if load64(a + ST_A_EXISTS) == 1 {
            na = na + 1;
            ns = wadd(ns, sn_nslots(a));
        }
        i = i + 1;
    }
    sn_header(epoch_len, na, ns, st_cn, 0);
    sn_n = SN_HDR;
    i = 0;
    while i < st_an fuel 1099511627776 {
        let a = sn_acct(i);
        if load64(a + ST_A_EXISTS) == 1 {
            sn_b32(a + ST_A_ADDR);
            sn_u64(load64(a + ST_A_NONCE));
            sn_b32(a + ST_A_BAL);
            sn_b32(a + ST_A_CH);
            sn_b32(a + ST_A_CC);
            sn_u64(sn_nslots(a));
            let s = load64(a + ST_A_SLOTS);
            while s != 0 fuel 1099511627776 {
                let r = sn_slot(s);
                if st_is_zero32(r + ST_S_VAL) == 0 {
                    let o = sn_room(64);
                    let d = mpt_sl(sn_b(), SN_BUF, o, 64);
                    st_cp32(d, r + ST_S_RAW);
                    st_cp32(d + 32, r + ST_S_VAL);
                    sn_n = o + 64;
                }
                s = load64(r + ST_S_NEXT);
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < st_cn fuel 1099511627776 {
        sn_code_out(sn_code(i));
        i = i + 1;
    }
    sn_cna = na;
    sn_cns = ns;
    sn_cnc = st_cn;
    return 0;
}

fn snap_write(epoch_len: u64) -> u64 {
    imp_st_mark(ST_COMMIT);
    sn_init();
    sf_init();
    let t0 = fol_now_us();
    if st_in_block == 1 {
        state_abort();
    }
    sn_err = 0;
    sn_total = 0;
    sn_n = 0;
    if sn_keep != 0 {
        sn_kept_path();
    }
    let tp = sn_tp();
    sn_fd = sn_sys(2, 0, tp, SN_PATH, 577, tp);
    if slt(sn_fd, 0) == 1 {
        sn_word(10);
        put('\n');
        flush();
        return 1;
    }
    let na = 0;
    let ns = 0;
    let nc = 0;
    if sn_keep == 2 {
        sn_delta_body(epoch_len);
    } else {
        sn_full_body(epoch_len);
    }
    na = sn_cna;
    ns = sn_cns;
    nc = sn_cnc;
    let o = sn_room(16);
    let t = mpt_sl(sn_b(), SN_BUF, o, 16);
    sn_magic(t, 1);
    store64(t + 8, wadd(sn_total, wadd(o, 16)));
    sn_n = wadd(o, 16);
    sn_flush();
    if sn_err == 0 && slt(sn_fdop(74, sn_fd, 0, 0), 0) == 1 {
        sn_err = 1;
    }
    syscall6(3, sn_fd, 0, 0, 0, 0, 0);
    if sn_err == 0 && slt(sn_sys(82, 0, tp, SN_PATH, 0, sn_pp()), 0) == 1 {
        sn_err = 1;
    }
    if sn_err == 1 {
        sn_word(10);
        put('\n');
        flush();
        return 1;
    }
    sn_word(0);
    put(' ');
    put_num(imp_p_number);
    sn_kv(2, sn_total);
    sn_kv(3, na);
    sn_kv(4, ns);
    sn_kv(5, nc);
    sn_kv(6, fol_now_us() - t0);
    if imp_p_state_root == 0 {
        exit(89);
    }
    sn_root(imp_p_state_root);
    if sn_yoff != 0 {
        sn_kv(13, sn_yoff - 1);
    }
    put('\n');
    flush();
    imp_st_mark(ST_SNAP);
    return 0;
}

// ---- load ----

@total fn sn_bad(at: u64) -> u64 {
    sn_word(1);
    put(' ');
    put_num(at);
    put(' ');
    sn_word(7);
    put('=');
    sn_word(9);
    put('\n');
    flush();
    return 1;
}

// A loaded snapshot's (or delta's) header: its block becomes the parent
// of the next one (imp_have_parent = ok), the fin state as it was.
@span(h, SN_HDR) fn sn_apply_header(h: u64, ok: u64) -> u64 {
    if imp_p_hash == 0 || imp_p_state_root == 0 || nfin_ids == 0 {
        exit(89);
    }
    let num = load64(h + 16);
    let i = 0;
    // the snapshot's block as the parent of the next one
    imp_have_parent = ok;
    imp_p_number = num;
    imp_p_ms = load64(h + 24);
    imp_p_gas_limit = load64(h + 32);
    imp_p_gas_used = load64(h + 40);
    imp_p_base_fee = load64(h + 48);
    imp_p_excess = load64(h + 56);
    imp_p_blob_used = load64(h + 64);
    sn_epoch_len = load64(h + 72);
    st_cp32(imp_p_hash, h + 264);
    st_cp32(imp_p_state_root, h + 296);
    nfin_seen = load64(h + 104);
    nfin_r_epoch = load64(h + 112);
    nfin_r_view = load64(h + 120);
    nfin_next = load64(h + 128);
    while i < NFIN_SLOTS fuel NFIN_SLOTS {
        nfin_valid[i] = load64(h + 136 + 8 * i);
        nfin_ep[i] = load64(h + 200 + 8 * i);
        i = i + 1;
    }
    rlp_copy(nfin_ids, h + 328, 96 * NFIN_SLOTS);
    return 0;
}

// sn_lpath opened and its size (sn_lsize): the descriptor, or a negative
// one when it cannot be opened (prints read_fail).
var sn_lsize: u64;
var sn_lgot: u64;
@total @span(return, 256) fn sn_st() -> u64 {
    if sn_stat == 0 {
        exit(89);
    }
    return sn_stat;
}
fn sn_open_load() -> u64 {
    let lp = sn_lp();
    let fd = sn_sys(2, 0, lp, SN_PATH, 0, lp);
    if slt(fd, 0) == 1 {
        sn_word(11);
        put('\n');
        flush();
        return fd;
    }
    // fstat(2): st_size at offset 48
    let st = sn_st();
    store64(st + 48, 0);
    sn_sys(5, fd, st, 256, 0, st);
    sn_lsize = load64(st + 48);
    return fd;
}

// The size bytes of file fd (closed after) in memory: mapped private and
// populated (MAP_PRIVATE | MAP_POPULATE: its page cache pages, no copy and
// no zeroed memory), or read into fresh memory where mapping fails
// (sn_lgot: the bytes read). sn_fdop 11 unmaps it.
@span(return, size) fn sn_readf(fd: u64, size: u64) -> u64 {
    if size > 1099511627776 {
        exit(89);
    }
    let h = sn_map(fd, size, 0, 0);
    if h != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        sn_lgot = size;
        return h;
    }
    let cap = size + 8;
    let b = nd_mmap(cap);
    sn_lmap = b;
    sn_lmlen = cap;
    let got = 0;
    while got < size fuel 1073741824 {
        let r = syscall6(0, fd, mpt_sl(b, cap, got, size - got), size - got, 0, 0, 0);
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                break;
            }
        } else if r == 0 || r > size - got {
            break;
        } else {
            got = got + r;
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    sn_lgot = got;
    return mpt_sl(b, cap, 0, size);
}

// The slot-key arrays as spans (halt before sn_init).
@total @span(return, SN_KW) fn sn_ks() -> u64 {
    if sn_ksrc == 0 {
        exit(89);
    }
    return sn_ksrc;
}
@total @span(return, SN_KW) fn sn_kl() -> u64 {
    if sn_klen == 0 {
        exit(89);
    }
    return sn_klen;
}
@total @span(return, SN_KW) fn sn_kd() -> u64 {
    if sn_kdst == 0 {
        exit(89);
    }
    return sn_kdst;
}
@total @span(return, SN_KO) fn sn_ko() -> u64 {
    if sn_kout == 0 {
        exit(89);
    }
    return sn_kout;
}
@total @span(return, SN_KW) fn sn_kc() -> u64 {
    if sn_kcell == 0 {
        exit(89);
    }
    return sn_kcell;
}

// m (<= SN_KB) slots of account a at bp (64 bytes each: slot, value):
// their trie keys hashed together (keccak256_many, unless nohash), each
// slot's table cell and the record in it read ahead of its insert, the
// reads overlapping each other and the hashing (sn_touch); 0 when a slot
// does not load.
@span(bp, m * 64) fn sn_slots(a: u64, bp: u64, m: u64, nohash: u64) -> u64 {
    if m > SN_KB {
        exit(89);
    }
    let kc = sn_kc();
    let ks = sn_ks();
    let kl = sn_kl();
    let kd = sn_kd();
    let ko = sn_ko();
    let q = 0;
    let tc = 0;
    while q < m fuel SN_KB {
        let c = st_hidx(st_skey(a, bp + 64 * q), 40) & wsub(st_scap, 1);
        store64(kc + 8 * q, c);
        tc = tc ^ st_sent(c);
        q = q + 1;
    }
    q = 0;
    while q < m fuel SN_KB {
        store64(ks + 8 * q, bp + 64 * q);
        store64(kl + 8 * q, 32);
        store64(kd + 8 * q, ko + 32 * q);
        q = q + 1;
    }
    if nohash == 0 {
        keccak256_many(m, ks, kl, kd);
    }
    // and the records already in those cells (probe compares keys)
    q = 0;
    while q < m fuel SN_KB {
        let r = st_srec(st_sent(load64(kc + 8 * q)));
        if r != 0 {
            tc = tc ^ load64(r);
        }
        q = q + 1;
    }
    sn_touch = sn_touch ^ tc;
    q = 0;
    while q < m fuel SN_KB {
        if st_load_slot(a, bp + 64 * q, ko + 32 * q, bp + 64 * q + 32) == 0 {
            return 0;
        }
        q = q + 1;
    }
    return 1;
}

// The codes of a snapshot or delta from offset off of h (size bytes, the
// trailer at end): each checked against its hash and loaded; the offset
// past them, or 0 when one is bad.
@span(h, size) fn sn_codes(h: u64, size: u64, off: u64, end: u64, nc: u64) -> u64 {
    if end > size {
        return 0;
    }
    let hk = sn_s() + 32;
    let i = 0;
    while i < nc fuel 1099511627776 {
        if off > end || end - off < 40 {
            return 0;
        }
        let cp = mpt_sl(h, size, off, 40);
        let cl = load64(cp + 32);
        if cl > end - off - 40 {
            return 0;
        }
        let data = mpt_sl(h, size, off + 40, cl);
        st_keccak256(data, cl, hk);
        if st_eq(hk, cp, 32) == 0 {
            return 0;
        }
        let d = st_load_code(cp, cl);
        if d == 0 {
            return 0;
        }
        rlp_copy(d, data, cl);
        off = off + 40 + ((cl + 7) / 8) * 8;
        i = i + 1;
    }
    return off;
}

fn snap_load() -> u64 {
    sn_init();
    sf_init();
    let t0 = fol_now_us();
    // an image (TLIMG001) is mapped, not read
    let lp = sn_lp();
    let ifd = sn_sys(2, 0, lp, SN_PATH, 0, lp);
    if slt(ifd, 0) == 0 {
        let s = sn_s();
        store64(s, 0);
        if sn_sys(17, ifd, s, 8, 0, s) == 8 && st_eq(s, bufaddr(sn_imagic), 8) == 1 {
            return sn_load_image(ifd, t0);
        }
        syscall6(3, ifd, 0, 0, 0, 0, 0);
    }
    let fd = sn_open_load();
    if slt(fd, 0) == 1 {
        return 1;
    }
    let size = sn_lsize;
    let h = sn_readf(fd, size);
    let got = sn_lgot;
    let mg = sn_s();
    sn_magic(mg, 0);
    let acc = SN_ACC;
    if size >= 8 && st_eq(h, mg, 8) == 0 {
        sn_magic(mg, 2);
        acc = SN_ACC1;
    }
    if got != size || size < SN_HDR + 16 || st_eq(h, mg, 8) == 0 {
        return sn_bad(0);
    }
    let num = load64(h + 16);
    sn_magic(mg, 1);
    let tr = mpt_sl(h, size, size - 16, 16);
    if st_eq(tr, mg, 8) == 0 || load64(tr + 8) != size - 16 {
        return sn_bad(num);
    }
    if load64(h + 8) != imp_chain {
        return sn_bad(num);
    }
    let na = load64(h + 80);
    let ns = load64(h + 88);
    let nc = load64(h + 96);
    let off = SN_HDR;
    let end = size - 16;
    let hk = sn_s() + 32;
    // with workers the slots' trie keys are hashed in them (st_compact),
    // over the slot slab shared while the load runs
    let nohash = 0;
    if sn_par > 1 && st_share_slab() == 0 {
        nohash = 1;
        st_need_hash = 1;
    }
    let i = 0;
    while i < na fuel 1099511627776 {
        if off > end || end - off < acc {
            return sn_bad(num);
        }
        let rp = mpt_sl(h, size, off, acc);
        st_keccak256(rp, 20, hk);
        let a = st_load_acct(rp, hk, load64(rp + 32), rp + 40, rp + 72);
        if a == 0 {
            return sn_bad(num);
        }
        let k = load64(rp + acc - 8);
        if sn_par > 1 {
            st_load_count(a, k);
        }
        if acc == SN_ACC {
            st_load_cc(a, rp + 104);
        }
        off = off + acc;
        if k > (end - off) / 64 {
            return sn_bad(num);
        }
        // the slots' trie keys hashed SN_KB at a time (keccak256_many)
        let j = 0;
        while j < k fuel 1099511627776 {
            let m = k - j;
            if m > SN_KB {
                m = SN_KB;
            }
            if sn_slots(a, mpt_sl(h, size, off, 64 * m), m, nohash) == 0 {
                return sn_bad(num);
            }
            off = off + 64 * m;
            j = j + m;
        }
        i = i + 1;
    }
    off = sn_codes(h, size, off, end, nc);
    if off == 0 || off != end {
        return sn_bad(num);
    }
    sf_gen = 0;
    let t1 = fol_now_us();
    // (no output buffered across the workers' fork)
    flush();
    st_par_w = sn_par;
    st_par_split = sn_split;
    st_load_done(num);
    st_par_w = 0;
    let root = sn_s() + 64;
    state_root(root);
    let tt = fol_now_us() - t1;
    let hd = mpt_sl(h, size, 0, SN_HDR);
    let ok = st_eq(root, hd + 296, 32);
    sn_apply_header(hd, ok);
    sn_word(1);
    put(' ');
    put_num(num);
    sn_kv(3, na);
    sn_kv(4, ns);
    sn_kv(5, nc);
    sn_kv(2, size);
    sn_kv(6, fol_now_us() - t0);
    sn_kv(14, tt);
    if sn_par > 1 {
        sn_kv(15, sn_par);
    }
    sn_root(hd + 296);
    put(' ');
    sn_word(7);
    put('=');
    if ok == 1 {
        sn_word(8);
    } else {
        sn_word(9);
    }
    put('\n');
    flush();
    sn_fdop(11, 0, 0, 0);
    return 1 - ok;
}
// ---- deltas ----
// "P <every> <path> 2" after a U line: a delta to <path>.<number> after
// every block <every> blocks past the loaded snapshot's: magic "TLSNAPD1",
// the same header (accounts, slots and codes counting the delta's), then
// every account record written since the load (st_track_begin): address
// (32), nonce, balance (32), code hash (32), config commitment (32),
// exists; every slot record written since: its account's address (32),
// slot (32), value (32, zero included); every code entry created since,
// as in a snapshot; the trailer. Applied over the state of that load (a
// follower forked after it, drivers/node_follow.tl X lines) it gives the
// state of <number>, which the load checks against the header's root.
const SN_DACC = 144;
const SN_DSLOT = 96;

// The set bits of change bitmap s (0 accounts, 1 slots) below n.
fn sn_bits(s: u64, n: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let w = st_trk_w(s, i >> 6);
        if w == 0 {
            i = (i | 63) + 1;
        } else {
            c = c + ((w >> (i & 63)) & 1);
            i = i + 1;
        }
    }
    return c;
}

fn sn_delta_body(epoch_len: u64) -> u64 {
    let na = sn_bits(0, st_an);
    let ns = sn_bits(1, st_sn);
    sn_header(epoch_len, na, ns, wsub(st_cn, st_trk_cn), 3);
    sn_n = SN_HDR;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let w = st_trk_w(0, i >> 6);
        if w == 0 {
            i = (i | 63) + 1;
        } else {
            if ((w >> (i & 63)) & 1) == 1 {
                let a = sn_acct(i);
                sn_b32(a + ST_A_ADDR);
                sn_u64(load64(a + ST_A_NONCE));
                sn_b32(a + ST_A_BAL);
                sn_b32(a + ST_A_CH);
                sn_b32(a + ST_A_CC);
                sn_u64(load64(a + ST_A_EXISTS));
            }
            i = i + 1;
        }
    }
    i = 0;
    while i < st_sn fuel 1099511627776 {
        let w = st_trk_w(1, i >> 6);
        if w == 0 {
            i = (i | 63) + 1;
        } else {
            if ((w >> (i & 63)) & 1) == 1 {
                let s = sn_slot(wadd(st_sslab, wmul(ST_S_SIZE, i)));
                let a = st_arec(load64(s + ST_S_ACCT));
                if a == 0 {
                    exit(89);
                }
                sn_b32(a + ST_A_ADDR);
                sn_b32(s + ST_S_RAW);
                sn_b32(s + ST_S_VAL);
            }
            i = i + 1;
        }
    }
    i = st_trk_cn;
    while i < st_cn fuel 1099511627776 {
        sn_code_out(sn_code(i));
        i = i + 1;
    }
    sn_cna = na;
    sn_cns = ns;
    sn_cnc = wsub(st_cn, st_trk_cn);
    return 0;
}

// U's state plus the delta at sn_lpath (snap_get_path(1)): applied as
// writes, the state root checked against the delta's header; its block
// becomes the parent. Prints the snapshot_load line. 0 ok, 1 bad.
fn snap_load_delta() -> u64 {
    sn_init();
    let t0 = fol_now_us();
    let fd = sn_open_load();
    if slt(fd, 0) == 1 {
        return 1;
    }
    let size = sn_lsize;
    let h = sn_readf(fd, size);
    let mg = sn_s();
    sn_magic(mg, 3);
    if sn_lgot != size || size < SN_HDR + 16 || st_eq(h, mg, 8) == 0 {
        return sn_bad(0);
    }
    let num = load64(h + 16);
    sn_magic(mg, 1);
    let tr = mpt_sl(h, size, size - 16, 16);
    if st_eq(tr, mg, 8) == 0 || load64(tr + 8) != size - 16 || load64(h + 8) != imp_chain {
        return sn_bad(num);
    }
    let na = load64(h + 80);
    let ns = load64(h + 88);
    let nc = load64(h + 96);
    let off = SN_HDR;
    let end = size - 16;
    if na > (end - off) / SN_DACC {
        return sn_bad(num);
    }
    let i = 0;
    while i < na fuel 1099511627776 {
        let rp = mpt_sl(h, size, off, SN_DACC);
        if st_delta_acct(rp, load64(rp + 136) & 1, load64(rp + 32), rp + 40, rp + 72, rp + 104) == 0 {
            return sn_bad(num);
        }
        off = off + SN_DACC;
        i = i + 1;
    }
    if ns > (end - off) / SN_DSLOT {
        return sn_bad(num);
    }
    let last = sn_s() + 128;
    st_zero32(last);
    let a = 0;
    i = 0;
    while i < ns fuel 1099511627776 {
        let rp = mpt_sl(h, size, off, SN_DSLOT);
        if a == 0 || st_eq(last, rp, 32) == 0 {
            a = st_aget(rp);
            if a == 0 {
                return sn_bad(num);
            }
            st_cp32(last, rp);
        }
        if st_delta_slot(a, rp + 32, rp + 64) == 0 {
            return sn_bad(num);
        }
        off = off + SN_DSLOT;
        i = i + 1;
    }
    off = sn_codes(h, size, off, end, nc);
    if off == 0 || off != end {
        return sn_bad(num);
    }
    let root = sn_s() + 64;
    state_root(root);
    let hd = mpt_sl(h, size, 0, SN_HDR);
    let ok = st_eq(root, hd + 296, 32);
    sn_apply_header(hd, ok);
    sn_word(1);
    put(' ');
    put_num(num);
    sn_kv(3, na);
    sn_kv(4, ns);
    sn_kv(5, nc);
    sn_kv(2, size);
    sn_kv(6, fol_now_us() - t0);
    sn_root(hd + 296);
    put(' ');
    sn_word(7);
    put('=');
    if ok == 1 {
        sn_word(8);
    } else {
        sn_word(9);
    }
    put('\n');
    flush();
    sn_fdop(11, 0, 0, 0);
    return 1 - ok;
}

// P's keep 2: record what changes from here on (the state as loaded).
fn snap_track_begin() -> u64 {
    st_track_begin();
    return 0;
}
// ---- memory images ----
// "I <path>" (right after a U line, or between blocks): the state as a
// memory image (store/state.tl st_img_*) at <path> (written to
// <path>.tmp, then renamed): page 0 holds the magic "TLIMG001", the state's
// ST_IMG_W words at 8, each region's file offset at 1024 and the snapshot
// header (as a snapshot's) at 2048; each region's used bytes follow from
// its offset (4096-aligned), with 1 MiB runs of zeros left as holes. A U
// line naming an image loads it instead of a snapshot, with no parse, no
// hashing and no trie build: the tables and small slabs are read into the
// state's own memory (huge pages, holes skipped) and the slot slab and the
// node pool mapped copy on write (st_img_mapped), so the load takes a few
// hundred milliseconds and pages fault in as blocks touch them; with split 1
// ("U <image> <workers> 1") every region is read. The state root is the
// account trie's cached one, checked against the header like a snapshot's. An
// image only loads into a build of the same state layout (st_img_same:
// otherwise snapshot_root=bad, exit 9 as for any bad snapshot); every
// block after it is checked as after a snapshot. Prints "image <number>
// bytes= us=" or image_fail; 0 written, 1 not.
const SN_IMG_HDR = 4096;
const SN_IMG_RUN = 1048576;
var sn_imagic: [u8; 8] = "TLIMG001";
var sn_itmp: u64;      // arena 4096: the image's path.tmp
@total @span(return, SN_PATH) fn sn_it() -> u64 {
    if sn_itmp == 0 {
        exit(89);
    }
    return sn_itmp;
}

@total fn sn_img_fail() -> u64 {
    sn_word(17);
    put('\n');
    flush();
    return 1;
}

// 1 when the n bytes at p are all zero (n a multiple of 32).
@span(p, n) fn sn_zero(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && n - i >= 32 fuel 1099511627776 {
        if (load64(p + i) | load64(p + i + 8) | load64(p + i + 16) | load64(p + i + 24)) != 0 {
            return 0;
        }
        i = i + 32;
    }
    return 1;
}

// pwrite(2) of n bytes at p to file offset off, whole; 0 ok.
@span(p, n) fn sn_pwrite(fd: u64, p: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel 1073741824 {
        let c = mpt_sl(p, n, k, n - k);
        let r = sn_sys(18, fd, c, n - k, wadd(off, k), c);
        if slt(r, 0) == 1 || r == 0 {
            if r != wsub(0, 4) {
                return 1;
            }
        } else if r > n - k {
            return 1;
        } else {
            k = k + r;
        }
    }
    return 0;
}

fn snap_image_write(epoch_len: u64) -> u64 {
    imp_st_mark(ST_COMMIT);
    sn_init();
    sf_init();
    let t0 = fol_now_us();
    if st_in_block == 1 {
        state_abort();
    }
    state_root(sn_s() + 64);
    if st_img_ready() == 0 {
        return sn_img_fail();
    }
    if sn_itmp == 0 {
        sn_itmp = arena_alloc(SN_PATH);
    }
    let it = sn_it();
    let lp = sn_lp();
    let n = 0;
    while n < 4000 && load8(lp + n) != 0 fuel 4096 {
        store8(it + n, load8(lp + n));
        n = n + 1;
    }
    store8(it + n, '.');
    store8(it + n + 1, 't');
    store8(it + n + 2, 'm');
    store8(it + n + 3, 'p');
    store8(it + n + 4, 0);
    // page 0: the snapshot header (sn_header writes at sn_buf) moved to 2048
    sn_header(epoch_len, st_an, st_sn, st_cn, 0);
    let b = sn_b();
    let h = mpt_sl(b, SN_BUF, SN_IMG_HDR, SN_IMG_HDR);
    rlp_copy_from(h, SN_IMG_HDR, 2048, b, SN_BUF, 0, SN_HDR);
    let i = 0;
    while i < 2048 fuel 2048 {
        store64(h + i, 0);
        i = i + 8;
    }
    sn_imgmagic(h);
    let w = h + 8;
    st_img_words(w);
    let rt = w + 8 * (ST_IMG_FP + ST_IMG_G);
    let off = SN_IMG_HDR;
    i = 0;
    while i < ST_IMG_R fuel ST_IMG_R {
        store64(h + 1024 + 8 * i, off);
        off = wadd(off, wadd(load64(rt + 16 * i + 8), 4095) / 4096 * 4096);
        i = i + 1;
    }
    let fd = sn_sys(2, 0, it, SN_PATH, 577, it);
    if slt(fd, 0) == 1 {
        return sn_img_fail();
    }
    let bad = sn_pwrite(fd, h, SN_IMG_HDR, 0);
    i = 0;
    while i < ST_IMG_R && bad == 0 fuel ST_IMG_R {
        let len = wadd(load64(rt + 16 * i + 8), 4095) / 4096 * 4096;
        let fo = load64(h + 1024 + 8 * i);
        let a = st_img_reg(i, len);
        if a == 0 && len > 0 {
            bad = 1;
        }
        let k = 0;
        while k < len && bad == 0 fuel 1099511627776 {
            let m = len - k;
            if m > SN_IMG_RUN {
                m = SN_IMG_RUN;
            }
            let c = mpt_sl(a, len, k, m);
            if sn_zero(c, m) == 0 {
                bad = sn_pwrite(fd, c, m, wadd(fo, k));
            }
            k = k + m;
        }
        i = i + 1;
    }
    // the file's length past trailing holes (ftruncate)
    if bad == 0 && sn_fdop(77, fd, off, 0) != 0 {
        bad = 1;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if bad == 0 && slt(sn_sys(82, 0, it, SN_PATH, 0, lp), 0) == 1 {
        bad = 1;
    }
    if bad == 1 {
        return sn_img_fail();
    }
    sn_word(16);
    put(' ');
    put_num(imp_p_number);
    sn_kv(2, off);
    sn_kv(6, fol_now_us() - t0);
    put('\n');
    flush();
    return 0;
}

// "TLIMG001" at p.
@total @span(p, 8) fn sn_imgmagic(p: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, sn_imagic[i]);
        i = i + 1;
    }
    return 0;
}

// The data of file bytes [off, off + n) read into p (holes skipped: p is
// zero there already, SEEK_DATA / SEEK_HOLE); 0 ok.
@span(p, n) fn sn_pread_data(fd: u64, p: u64, n: u64, off: u64) -> u64 {
    if off > 1099511627776 * 1024 || n > 1099511627776 * 1024 {
        return 1;
    }
    let k = 0;
    while k < n fuel 1073741824 {
        let d = sn_fdop(8, fd, off + k, 3);
        if slt(d, 0) == 1 || d >= off + n {
            return 0;
        }
        if d < off + k {
            return 1;
        }
        let e = sn_fdop(8, fd, d, 4);
        if slt(e, 0) == 1 || e > off + n {
            e = off + n;
        }
        if e < d {
            return 1;
        }
        let q = d;
        while q < e fuel 1073741824 {
            let c = mpt_sl(p, n, q - off, e - q);
            let r = sn_sys(17, fd, c, e - q, q, c);
            if slt(r, 0) == 1 || r == 0 {
                if r != wsub(0, 4) {
                    return 1;
                }
            } else if r > e - q {
                return 1;
            } else {
                q = q + r;
            }
        }
        k = e - off;
    }
    return 0;
}

// U of an image (fd open on it, its magic checked): the regions read or
// mapped over the empty state, the globals taken, the root checked against the
// header. Prints the snapshot_load line (image=1). 0 ok, 1 bad.
fn sn_load_image(fd: u64, t0: u64) -> u64 {
    let h = mpt_sl(sn_b(), SN_BUF, 0, SN_IMG_HDR);
    let st = sn_st();
    store64(st + 48, 0);
    sn_sys(5, fd, st, 256, 0, st);
    let size = load64(st + 48);
    if size < SN_IMG_HDR || sn_sys(17, fd, h, SN_IMG_HDR, 0, h) != SN_IMG_HDR {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return sn_bad(0);
    }
    let sh = mpt_sl(h, SN_IMG_HDR, 2048, SN_HDR);
    let num = load64(sh + 16);
    let w = h + 8;
    if st_img_same(w) != 0 || load64(sh + 8) != imp_chain {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return sn_bad(num);
    }
    let rt = w + 8 * (ST_IMG_FP + ST_IMG_G);
    let i = 0;
    while i < ST_IMG_R fuel ST_IMG_R {
        let len = wadd(load64(rt + 16 * i + 8), 4095) / 4096 * 4096;
        let fo = load64(h + 1024 + 8 * i);
        if len > 0 {
            if fo > size || len > size - fo {
                syscall6(3, fd, 0, 0, 0, 0, 0);
                return sn_bad(num);
            }
            // the region where st_img_same found it, its mapping holding len
            let a = st_img_reg(i, len);
            if a == 0 || a != load64(rt + 16 * i) {
                syscall6(3, fd, 0, 0, 0, 0, 0);
                return sn_bad(num);
            }
            if sn_split != 1 && st_img_mapped(i) == 1 {
                // MAP_PRIVATE | MAP_FIXED over the region's first len bytes
                if sn_map(fd, len, a, fo) == 0 {
                    syscall6(3, fd, 0, 0, 0, 0, 0);
                    return sn_bad(num);
                }
            } else if sn_pread_data(fd, a, len, fo) != 0 {
                syscall6(3, fd, 0, 0, 0, 0, 0);
                return sn_bad(num);
            }
        }
        i = i + 1;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    st_img_take(w);
    sf_gen = 0;
    let root = sn_s() + 64;
    state_root(root);
    let ok = st_eq(root, sh + 296, 32);
    sn_apply_header(sh, ok);
    sn_word(1);
    put(' ');
    put_num(num);
    sn_kv(3, st_an);
    sn_kv(4, st_sn);
    sn_kv(5, st_cn);
    sn_kv(2, size);
    sn_kv(6, fol_now_us() - t0);
    sn_kv(16, 1);
    sn_root(sh + 296);
    put(' ');
    sn_word(7);
    put('=');
    if ok == 1 {
        sn_word(8);
    } else {
        sn_word(9);
    }
    put('\n');
    flush();
    return 1 - ok;
}
