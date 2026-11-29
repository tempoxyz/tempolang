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

const SN_HDR = 1096;
const SN_BUF = 67108864;
const SN_ACC = 144;
const SN_ACC1 = 112;   // TLSNAP01: no commitment

var sn_ready: u64;
const SN_KB = 4096;    // slot keys hashed per keccak256_many call on load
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
var sn_st: [u8; 144];  // struct stat (sn_fsize)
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
    sn_ksrc = nd_mmap(8 * SN_KB);
    sn_klen = nd_mmap(8 * SN_KB);
    sn_kdst = nd_mmap(8 * SN_KB);
    sn_kout = nd_mmap(32 * SN_KB);
    sn_kcell = nd_mmap(8 * SN_KB);
    sn_buf = nd_mmap(SN_BUF); nd_pool_note(sn_buf, SN_BUF, ND_P_SN_BUF);
    sn_path = nd_alloc(4096);
    sn_tmp = nd_alloc(4096);
    sn_lpath = nd_alloc(4096);
    sn_scr = nd_alloc(256);
    sn_ready = 1;
    return 0;
}

// ---- syscalls: each a typed site (tl0c/safety.tl sf_sys_ok), paths in
// their 4096 bytes ----

// open(2) of the NUL-terminated path in its 4096 bytes: to write (w 1:
// O_WRONLY | O_CREAT | O_TRUNC, mode 0644) or to read (w 0). The fd or a
// negative errno.
@total @span(path, 4096) fn sn_open(path: u64, w: u64) -> u64 {
    if w == 1 {
        return syscall6(2, path, 577, 420, 0, 0, 0);
    }
    return syscall6(2, path, 0, 0, 0, 0, 0);
}

@total fn sn_close(fd: u64) -> u64 {
    return syscall6(3, fd, 0, 0, 0, 0, 0);
}

// fsync(2) of fd (keep 0: ftruncate(2) to off instead) and close(2);
// then, when bad is 0 and that succeeded, rename(2) of the NUL-terminated
// from to to, each in its 4096 bytes. 0 when all of it succeeded, else 1.
@total @span(from, 4096, to, 4096) fn sn_commit(fd: u64, keep: u64, off: u64, bad: u64, from: u64, to: u64) -> u64 {
    let r = 0;
    if keep == 0 {
        r = syscall6(77, fd, off, 0, 0, 0, 0);
    } else {
        r = syscall6(74, fd, 0, 0, 0, 0, 0);
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if bad != 0 || r != 0 {
        return 1;
    }
    return syscall6(82, from, to, 0, 0, 0, 0) != 0;
}

// The open file's size from fstat(2) (0 when it fails).
@total fn sn_fsize(fd: u64) -> u64 {
    if syscall6(5, fd, bufaddr(sn_st), 0, 0, 0, 0) != 0 {
        return 0;
    }
    return load64(bufaddr(sn_st) + 48);
}

@total @span(p, n) fn sn_pread(fd: u64, p: u64, n: u64, off: u64) -> u64 {
    return syscall6(17, fd, p, n, off, 0, 0);
}

// The n bytes at p written to fd whole (write(2), or pwrite(2) at file
// offset off when at is 1), retried on EINTR and short writes: 0 ok, 1
// failed.
@total @span(p, n) fn sn_write(fd: u64, p: u64, n: u64, at: u64, off: u64) -> u64 {
    let k = 0;
    let it = 0;
    while k < n && it < 1073741824 fuel 1073741824 {
        it = it + 1;
        let r = 0;
        if at == 1 {
            r = syscall6(18, fd, p + k, n - k, wadd(off, k), 0, 0);
        } else {
            r = syscall6(1, fd, p + k, n - k, 0, 0, 0);
        }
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
    return k < n;
}

// The n bytes of fd (n its size from sn_fsize, at least 1) mapped
// read-only, private and populated: its page cache pages, no copy and no
// zeroed memory (sn_lmapped 1). Where mapping fails, fresh memory with as
// much of the file as read(2) gives (sn_lmapped 0, sn_lgot the bytes
// read). Either way n bytes, which sf_unmap(h, n) unmaps.
@total @span(return, n) fn sn_map_ro(fd: u64, n: u64) -> u64 {
    let h = syscall6(9, 0, n, 1, 32770, fd, 0);
    if h < 140737488355328 {
        sn_lmapped = 1;
        sn_lgot = n;
        return h;
    }
    sn_lmapped = 0;
    let b = nd_mmap(n);
    let got = 0;
    let it = 0;
    while got < n && it < 1073741824 fuel 1073741824 {
        it = it + 1;
        let r = syscall6(0, fd, b + got, n - got, 0, 0, 0);
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                break;
            }
        } else if r == 0 || r > n - got {
            break;
        } else {
            got = got + r;
        }
    }
    sn_lgot = got;
    return b;
}

// mmap(2) MAP_PRIVATE | MAP_FIXED of len bytes of fd at file offset fo
// over the region's len bytes at a: a, or a negative errno.
@total @span(a, len) fn sn_map_at(a: u64, len: u64, fd: u64, fo: u64) -> u64 {
    return syscall6(9, a, len, 3, 18, fd, fo);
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
fn sn_root(p: u64) -> u64 {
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
    let n = 0;
    while ip < in_len && inb[ip] != ' ' && inb[ip] != '\n' && inb[ip] != '\r' && n < 4000 fuel 4096 {
        if load == 1 {
            store8(sn_lpath + n, inb[ip]);
        } else {
            store8(sn_path + n, inb[ip]);
            store8(sn_tmp + n, inb[ip]);
        }
        ip = ip + 1;
        n = n + 1;
    }
    if load == 1 {
        store8(sn_lpath + n, 0);
        return n;
    }
    store8(sn_path + n, 0);
    sn_plen = n;
    store8(sn_tmp + n, '.');
    store8(sn_tmp + n + 1, 't');
    store8(sn_tmp + n + 2, 'm');
    store8(sn_tmp + n + 3, 'p');
    store8(sn_tmp + n + 4, 0);
    return n;
}

fn sn_flush() -> u64 {
    if sn_write(sn_fd, sn_buf, sn_n, 0, 0) != 0 {
        sn_err = 1;
        sn_n = 0;
        return 0;
    }
    sn_total = sn_total + sn_n;
    sn_n = 0;
    return 0;
}

fn sn_room(n: u64) -> u64 {
    let u = sn_n;
    if u > SN_BUF {                     // sn_n + n > SN_BUF
        sn_flush();
    } else if n > SN_BUF - u {
        sn_flush();
    }
    return 0;
}

fn sn_u64(v: u64) -> u64 {
    sn_room(8);
    store64(sn_buf + sn_n, v);
    sn_n = wadd(sn_n, 8);
    return 0;
}

fn sn_b32(p: u64) -> u64 {
    sn_room(32);
    st_cp32(sn_buf + sn_n, p);
    sn_n = wadd(sn_n, 32);
    return 0;
}

// n bytes at p, padded with zeros to a multiple of 8.
fn sn_bytes(p: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 1099511627776 {
        let c = n - k;
        if c > SN_BUF / 2 {
            c = SN_BUF / 2;
        }
        sn_room(c + 8);
        rlp_copy(sn_buf + sn_n, p + k, c);
        sn_n = sn_n + c;
        k = k + c;
    }
    while sn_n % 8 != 0 fuel 8 {
        store8(sn_buf + sn_n, 0);
        sn_n = sn_n + 1;
    }
    return 0;
}

fn sn_nslots(a: u64) -> u64 {
    let c = 0;
    let s = load64(a + ST_A_SLOTS);
    while s != 0 fuel 1099511627776 {
        if st_is_zero32(s + ST_S_VAL) == 0 {
            c = c + 1;
        }
        s = load64(s + ST_S_NEXT);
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
    let d = sn_scr + 128;
    let v = imp_p_number;
    let k = 0;
    while k == 0 || v > 0 fuel 24 {
        store8(d + k, '0' + v % 10);
        v = v / 10;
        k = k + 1;
    }
    let n = sn_plen;
    store8(sn_path + n, '.');
    n = n + 1;
    while k > 0 fuel 24 {
        k = k - 1;
        store8(sn_path + n, load8(d + k));
        n = n + 1;
    }
    mem_copy(sn_tmp, sn_path, n);
    store8(sn_path + n, 0);
    store8(sn_tmp + n, '.');
    store8(sn_tmp + n + 1, 't');
    store8(sn_tmp + n + 2, 'm');
    store8(sn_tmp + n + 3, 'p');
    store8(sn_tmp + n + 4, 0);
    return 0;
}

// The header (sn_buf, before any body) of a snapshot (kind 0) or delta
// (kind 3) of the last committed block.
fn sn_header(epoch_len: u64, na: u64, ns: u64, nc: u64, kind: u64) -> u64 {
    let h = sn_buf;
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
        let a = st_aslab + ST_A_SIZE * i;
        if load64(a + ST_A_EXISTS) == 1 {
            na = na + 1;
            ns = ns + sn_nslots(a);
        }
        i = i + 1;
    }
    sn_header(epoch_len, na, ns, st_cn, 0);
    sn_n = SN_HDR;
    i = 0;
    while i < st_an fuel 1099511627776 {
        let a = st_aslab + ST_A_SIZE * i;
        if load64(a + ST_A_EXISTS) == 1 {
            sn_b32(a + ST_A_ADDR);
            sn_u64(load64(a + ST_A_NONCE));
            sn_b32(a + ST_A_BAL);
            sn_b32(a + ST_A_CH);
            sn_b32(a + ST_A_CC);
            sn_u64(sn_nslots(a));
            let s = load64(a + ST_A_SLOTS);
            while s != 0 fuel 1099511627776 {
                if st_is_zero32(s + ST_S_VAL) == 0 {
                    sn_room(64);
                    st_cp32(sn_buf + sn_n, s + ST_S_RAW);
                    st_cp32(sn_buf + sn_n + 32, s + ST_S_VAL);
                    sn_n = sn_n + 64;
                }
                s = load64(s + ST_S_NEXT);
            }
        }
        i = i + 1;
    }
    i = 0;
    while i < st_cn fuel 1099511627776 {
        let e = st_cslab + ST_C_SIZE * i;
        sn_b32(e);
        sn_u64(load64(e + 40));
        sn_bytes(load64(e + 32), load64(e + 40));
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
    sn_fd = sn_open(sn_tmp, 1);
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
    sn_room(16);
    sn_magic(sn_buf + sn_n, 1);
    store64(sn_buf + sn_n + 8, sn_total + sn_n);
    sn_n = sn_n + 16;
    sn_flush();
    sn_err = sn_commit(sn_fd, 1, 0, sn_err, sn_tmp, sn_path);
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
fn sn_apply_header(h: u64, ok: u64) -> u64 {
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

// Maps sn_lpath whole, or reads it into fresh memory (sn_map_ro): its
// address (sn_lsize bytes, sn_lgot of them read), 0 when it cannot be
// opened (prints read_fail). A file shorter than a snapshot's header and
// trailer gives sn_scr with sn_lgot 0 (sn_bad follows).
var sn_lsize: u64;
var sn_lgot: u64;
var sn_lmapped: u64;   // sn_read mapped the file (munmap size) instead of reading it
fn sn_read() -> u64 {
    let fd = sn_open(sn_lpath, 0);
    if slt(fd, 0) == 1 {
        sn_word(11);
        put('\n');
        flush();
        return 0;
    }
    let size = sn_fsize(fd);
    sn_lsize = size;
    if size < SN_HDR + 16 {
        sn_close(fd);
        sn_lgot = 0;
        return sn_scr;
    }
    let h = sn_map_ro(fd, size);
    sn_close(fd);
    return h;
}

fn snap_load() -> u64 {
    sn_init();
    sf_init();
    let t0 = fol_now_us();
    // an image (TLIMG001) is mapped, not read
    let ifd = sn_open(sn_lpath, 0);
    if slt(ifd, 0) == 0 {
        store64(sn_scr, 0);
        if sn_pread(ifd, sn_scr, 8, 0) == 8 && st_eq(sn_scr, bufaddr(sn_imagic), 8) == 1 {
            return sn_load_image(ifd, t0);
        }
        sn_close(ifd);
    }
    let h = sn_read();
    if h == 0 {
        return 1;
    }
    let size = sn_lsize;
    let got = sn_lgot;
    let mg = sn_scr;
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
    if st_eq(h + size - 16, mg, 8) == 0 || load64(h + size - 8) != size - 16 {
        return sn_bad(num);
    }
    if load64(h + 8) != imp_chain {
        return sn_bad(num);
    }
    let na = load64(h + 80);
    let ns = load64(h + 88);
    let nc = load64(h + 96);
    let p = h + SN_HDR;
    let end = h + size - 16;
    let hk = sn_scr + 32;
    // with workers the slots' trie keys are hashed in them (st_compact),
    // over the slot slab shared while the load runs
    let nohash = 0;
    if sn_par > 1 && st_share_slab() == 0 {
        nohash = 1;
        st_need_hash = 1;
    }
    let i = 0;
    while i < na fuel 1099511627776 {
        if p + acc > end {
            return sn_bad(num);
        }
        st_keccak256(p, 20, hk);
        let a = st_load_acct(p, hk, load64(p + 32), p + 40, p + 72);
        if a == 0 {
            return sn_bad(num);
        }
        let k = load64(p + acc - 8);
        if sn_par > 1 {
            st_load_count(a, k);
        }
        if acc == SN_ACC {
            st_load_cc(a, p + 104);
        }
        p = p + acc;
        if k > (end - p) / 64 {
            return sn_bad(num);
        }
        // the slots' trie keys hashed SN_KB at a time (keccak256_many)
        let j = 0;
        while j < k fuel 1099511627776 {
            let m = k - j;
            if m > SN_KB {
                m = SN_KB;
            }
            // each slot's table cell read ahead of its insert, the reads
            // overlapping each other and the keys' hashing (sn_touch)
            let q = 0;
            let tc = 0;
            while q < m fuel SN_KB {
                let c = st_stab + 8 * (st_hidx(st_skey(a, p + 64 * q), 40) & (st_scap - 1));
                store64(sn_kcell + 8 * q, c);
                tc = tc ^ load64(c);
                q = q + 1;
            }
            q = 0;
            while q < m fuel SN_KB {
                store64(sn_ksrc + 8 * q, p + 64 * q);
                store64(sn_klen + 8 * q, 32);
                store64(sn_kdst + 8 * q, sn_kout + 32 * q);
                q = q + 1;
            }
            if nohash == 0 {
                keccak256_many(m, sn_ksrc, sn_klen, sn_kdst);
            }
            // and the records already in those cells (probe compares keys)
            q = 0;
            while q < m fuel SN_KB {
                let e = load64(load64(sn_kcell + 8 * q));
                if e != 0 {
                    tc = tc ^ load64(e);
                }
                q = q + 1;
            }
            sn_touch = sn_touch ^ tc;
            q = 0;
            while q < m fuel SN_KB {
                if st_load_slot(a, p, sn_kout + 32 * q, p + 32) == 0 {
                    return sn_bad(num);
                }
                p = p + 64;
                q = q + 1;
            }
            j = j + m;
        }
        i = i + 1;
    }
    i = 0;
    while i < nc fuel 1099511627776 {
        if p + 40 > end {
            return sn_bad(num);
        }
        let cl = load64(p + 32);
        if cl > end - p - 40 {
            return sn_bad(num);
        }
        st_keccak256(p + 40, cl, hk);
        if st_eq(hk, p, 32) == 0 {
            return sn_bad(num);
        }
        let d = st_load_code(p, cl);
        if d == 0 {
            return sn_bad(num);
        }
        rlp_copy(d, p + 40, cl);
        p = p + 40 + ((cl + 7) / 8) * 8;
        i = i + 1;
    }
    if p != end {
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
    let root = sn_scr + 64;
    state_root(root);
    let tt = fol_now_us() - t1;
    let ok = st_eq(root, h + 296, 32);
    sn_apply_header(h, ok);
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
    sn_root(h + 296);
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
    sf_unmap(h, size);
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

// The set bits of bitmap m below n.
fn sn_bits(m: u64, n: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        let w = load64(m + 8 * (i >> 6));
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
    let na = sn_bits(st_trk_a, st_an);
    let ns = sn_bits(st_trk_s, st_sn);
    sn_header(epoch_len, na, ns, st_cn - st_trk_cn, 3);
    sn_n = SN_HDR;
    let i = 0;
    while i < st_an fuel 1099511627776 {
        let w = load64(st_trk_a + 8 * (i >> 6));
        if w == 0 {
            i = (i | 63) + 1;
        } else {
            if ((w >> (i & 63)) & 1) == 1 {
                let a = st_aslab + ST_A_SIZE * i;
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
        let w = load64(st_trk_s + 8 * (i >> 6));
        if w == 0 {
            i = (i | 63) + 1;
        } else {
            if ((w >> (i & 63)) & 1) == 1 {
                let s = st_sslab + ST_S_SIZE * i;
                sn_b32(load64(s + ST_S_ACCT) + ST_A_ADDR);
                sn_b32(s + ST_S_RAW);
                sn_b32(s + ST_S_VAL);
            }
            i = i + 1;
        }
    }
    i = st_trk_cn;
    while i < st_cn fuel 1099511627776 {
        let e = st_cslab + ST_C_SIZE * i;
        sn_b32(e);
        sn_u64(load64(e + 40));
        sn_bytes(load64(e + 32), load64(e + 40));
        i = i + 1;
    }
    sn_cna = na;
    sn_cns = ns;
    sn_cnc = st_cn - st_trk_cn;
    return 0;
}

// U's state plus the delta at sn_lpath (snap_get_path(1)): applied as
// writes, the state root checked against the delta's header; its block
// becomes the parent. Prints the snapshot_load line. 0 ok, 1 bad.
fn snap_load_delta() -> u64 {
    sn_init();
    let t0 = fol_now_us();
    let h = sn_read();
    if h == 0 {
        return 1;
    }
    let size = sn_lsize;
    let mg = sn_scr;
    sn_magic(mg, 3);
    if sn_lgot != size || size < SN_HDR + 16 || st_eq(h, mg, 8) == 0 {
        return sn_bad(0);
    }
    let num = load64(h + 16);
    sn_magic(mg, 1);
    if st_eq(h + size - 16, mg, 8) == 0 || load64(h + size - 8) != size - 16 || load64(h + 8) != imp_chain {
        return sn_bad(num);
    }
    let na = load64(h + 80);
    let ns = load64(h + 88);
    let nc = load64(h + 96);
    let p = h + SN_HDR;
    let end = h + size - 16;
    if na > (end - p) / SN_DACC {
        return sn_bad(num);
    }
    let i = 0;
    while i < na fuel 1099511627776 {
        if st_delta_acct(p, load64(p + 136) & 1, load64(p + 32), p + 40, p + 72, p + 104) == 0 {
            return sn_bad(num);
        }
        p = p + SN_DACC;
        i = i + 1;
    }
    if ns > (end - p) / SN_DSLOT {
        return sn_bad(num);
    }
    let last = sn_scr + 128;
    st_zero32(last);
    let a = 0;
    i = 0;
    while i < ns fuel 1099511627776 {
        if a == 0 || st_eq(last, p, 32) == 0 {
            a = st_aget(p);
            if a == 0 {
                return sn_bad(num);
            }
            st_cp32(last, p);
        }
        if st_delta_slot(a, p + 32, p + 64) == 0 {
            return sn_bad(num);
        }
        p = p + SN_DSLOT;
        i = i + 1;
    }
    let hk = sn_scr + 32;
    i = 0;
    while i < nc fuel 1099511627776 {
        if p + 40 > end {
            return sn_bad(num);
        }
        let cl = load64(p + 32);
        if cl > end - p - 40 {
            return sn_bad(num);
        }
        st_keccak256(p + 40, cl, hk);
        if st_eq(hk, p, 32) == 0 {
            return sn_bad(num);
        }
        let d = st_load_code(p, cl);
        if d == 0 {
            return sn_bad(num);
        }
        rlp_copy(d, p + 40, cl);
        p = p + 40 + ((cl + 7) / 8) * 8;
        i = i + 1;
    }
    if p != end {
        return sn_bad(num);
    }
    let root = sn_scr + 64;
    state_root(root);
    let ok = st_eq(root, h + 296, 32);
    sn_apply_header(h, ok);
    sn_word(1);
    put(' ');
    put_num(num);
    sn_kv(3, na);
    sn_kv(4, ns);
    sn_kv(5, nc);
    sn_kv(2, size);
    sn_kv(6, fol_now_us() - t0);
    sn_root(h + 296);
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
    sf_unmap(h, size);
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

@total fn sn_img_fail() -> u64 {
    sn_word(17);
    put('\n');
    flush();
    return 1;
}

// 1 when the n bytes at p are all zero.
fn sn_zero(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if (load64(p + i) | load64(p + i + 8) | load64(p + i + 16) | load64(p + i + 24)) != 0 {
            return 0;
        }
        i = i + 32;
    }
    return 1;
}

fn snap_image_write(epoch_len: u64) -> u64 {
    imp_st_mark(ST_COMMIT);
    sn_init();
    sf_init();
    let t0 = fol_now_us();
    if st_in_block == 1 {
        state_abort();
    }
    state_root(sn_scr + 64);
    if sr3_img_ready() == 0 {
        return sn_img_fail();
    }
    if sn_itmp == 0 {
        sn_itmp = arena_alloc(4096);
    }
    let n = 0;
    while load8(sn_lpath + n) != 0 && n < 4000 fuel 4096 {
        store8(sn_itmp + n, load8(sn_lpath + n));
        n = n + 1;
    }
    store8(sn_itmp + n, '.');
    store8(sn_itmp + n + 1, 't');
    store8(sn_itmp + n + 2, 'm');
    store8(sn_itmp + n + 3, 'p');
    store8(sn_itmp + n + 4, 0);
    // page 0: the snapshot header (sn_header writes at sn_buf) moved to 2048
    sn_header(epoch_len, st_an, st_sn, st_cn, 0);
    let h = sn_buf + SN_IMG_HDR;
    rlp_copy(h + 2048, sn_buf, SN_HDR);
    let i = 0;
    while i < 2048 fuel 2048 {
        store64(h + i, 0);
        i = i + 8;
    }
    rlp_copy(h, bufaddr(sn_imagic), 8);
    let w = h + 8;
    st_img_words(w);
    let rt = w + 8 * (ST_IMG_FP + ST_IMG_G);
    let off = SN_IMG_HDR;
    i = 0;
    while i < ST_IMG_R fuel ST_IMG_R {
        store64(h + 1024 + 8 * i, off);
        off = off + (load64(rt + 16 * i + 8) + 4095) / 4096 * 4096;
        i = i + 1;
    }
    let fd = sn_open(sn_itmp, 1);
    if slt(fd, 0) == 1 {
        return sn_img_fail();
    }
    let bad = sn_write(fd, h, SN_IMG_HDR, 1, 0);
    i = 0;
    while i < ST_IMG_R && bad == 0 fuel ST_IMG_R {
        let a = load64(rt + 16 * i);
        let len = (load64(rt + 16 * i + 8) + 4095) / 4096 * 4096;
        let fo = load64(h + 1024 + 8 * i);
        let k = 0;
        while k < len && bad == 0 fuel 1099511627776 {
            let m = len - k;
            if m > SN_IMG_RUN {
                m = SN_IMG_RUN;
            }
            if sn_zero(a + k, m) == 0 {
                bad = sn_write(fd, a + k, m, 1, fo + k);
            }
            k = k + m;
        }
        i = i + 1;
    }
    // the file's length past trailing holes (ftruncate)
    bad = sn_commit(fd, 0, off, bad, sn_itmp, sn_lpath);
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

// The data of file bytes [off, off + n) read into p (holes skipped: p is
// zero there already, SEEK_DATA / SEEK_HOLE); 0 ok.
// An off past 2^62 or n past 2^62 is refused (1): file offsets are below
// 2^63, and the walk's own offsets then never wrap.
fn sn_pread_data(fd: u64, p: u64, n: u64, off: u64) -> u64 {
    if off >= 4611686018427387904 || n >= 4611686018427387904 {
        return 1;
    }
    let end = off + n;
    let k = 0;
    let it = 0;
    while k < n && it < 1073741824 fuel 1073741824 {
        it = it + 1;
        let d = syscall6(8, fd, off + k, 3, 0, 0, 0);
        if slt(d, 0) == 1 || d >= end {
            return 0;
        }
        if d < off + k {
            return 1;
        }
        let e = syscall6(8, fd, d, 4, 0, 0, 0);
        if slt(e, 0) == 1 || e > end || e <= d {
            e = end;
        }
        let q = d - off;
        let qe = e - off;
        let jt = 0;
        while q < qe && jt < 1073741824 fuel 1073741824 {
            jt = jt + 1;
            let r = sn_pread(fd, p + q, qe - q, off + q);
            if slt(r, 0) == 1 || r == 0 {
                if r != wsub(0, 4) {
                    return 1;
                }
            } else if r > qe - q {
                return 1;
            } else {
                q = q + r;
            }
        }
        if q < qe {
            return 1;
        }
        k = qe;
    }
    return k < n;
}

// U of an image (fd open on it, its magic checked): the regions read or
// mapped over the empty state, the globals taken, the root checked against the
// header. Prints the snapshot_load line (image=1). 0 ok, 1 bad.
fn sn_load_image(fd: u64, t0: u64) -> u64 {
    let h = sn_buf;
    let size = sn_fsize(fd);
    if size < SN_IMG_HDR || sn_pread(fd, h, SN_IMG_HDR, 0) != SN_IMG_HDR {
        sn_close(fd);
        return sn_bad(0);
    }
    let sh = h + 2048;
    let num = load64(sh + 16);
    let w = h + 8;
    if st_img_same(w) != 0 || load64(sh + 8) != imp_chain {
        sn_close(fd);
        return sn_bad(num);
    }
    let rt = w + 8 * (ST_IMG_FP + ST_IMG_G);
    let i = 0;
    while i < ST_IMG_R fuel ST_IMG_R {
        let a = load64(rt + 16 * i);
        let len = (load64(rt + 16 * i + 8) + 4095) / 4096 * 4096;
        let fo = load64(h + 1024 + 8 * i);
        if len > 0 {
            if fo + len > size {
                sn_close(fd);
                return sn_bad(num);
            }
            if sn_split != 1 && st_img_mapped(i) == 1 {
                // MAP_PRIVATE | MAP_FIXED over the region's first len bytes
                if sn_map_at(a, len, fd, fo) != a {
                    sn_close(fd);
                    return sn_bad(num);
                }
            } else if sn_pread_data(fd, a, len, fo) != 0 {
                sn_close(fd);
                return sn_bad(num);
            }
        }
        i = i + 1;
    }
    sn_close(fd);
    st_img_take(w);
    sf_gen = 0;
    let root = sn_scr + 64;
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
@legacy;
