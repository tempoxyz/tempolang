// ---- TEMPOSB v1 ----

var dd_sbmagic: [u8; 8] = "TEMPOSB";
var dd_st: [u8; 256];        // fstat's struct stat (dd_sys_fsize)

// Its open fd, or a negative errno; path is NUL-terminated in its 4200 bytes.
@trusted("raw syscall: open(path, O_RDONLY) of a path datadir_tool's dt_arg NUL-terminates within 4200 bytes") @span(path, 4200) fn dd_sys_open_ro(path: u64) -> u64 {
    return syscall6(2, path, 0, 0, 0, 0, 0);
}

@trusted("raw syscall: close(fd)") fn dd_sys_close(fd: u64) -> u64 {
    return syscall6(3, fd, 0, 0, 0, 0, 0);
}

// The open file's size (0 when fstat fails).
@trusted("raw syscall: fstat into its own 256-byte dd_st (a struct stat is 144 bytes); st_size at +48") fn dd_sys_fsize(fd: u64) -> u64 {
    if syscall6(5, fd, bufaddr(dd_st), 0, 0, 0, 0) != 0 {
        return 0;
    }
    return load64(bufaddr(dd_st) + 48);
}

@trusted("raw syscall: lseek(fd, 0, SEEK_SET)") fn dd_sys_rewind(fd: u64) -> u64 {
    return syscall6(8, fd, 0, 0, 0, 0, 0);
}

@trusted("raw syscall: pread(fd) of at most n bytes at off into the n-byte span p") @span(p, n) fn dd_sys_pread(fd: u64, p: u64, n: u64, off: u64) -> u64 {
    return syscall6(17, fd, p, n, off, 0, 0);
}

// n bytes at off (fewer at the end of the file or on an error).
@span(buf, n) @pre(n <= 8192) fn dd_pread(fd: u64, buf: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    let t = 0;
    while t < 4294967296 && k < n fuel 4294967296 {
        t = t + 1;
        let room = n - k;
        let r = dd_sys_pread(fd, mpt_sl(buf, n, k, room), room, wadd(off, k));
        if r == 0 {
            return k;
        }
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                return k;
            }
        } else {
            if r > room {
                exit(70);
            }
            k = wadd(k, r);
            if k > n {
                exit(70);
            }
        }
    }
    return k;
}

@span(h, 40) fn dd_check_header(h: u64) -> u64 {
    if eng_eq(h, bufaddr(dd_sbmagic), 8) == 0 {
        dd_fail(4, 3);
    }
    if load8(h + 8) != 0 || load8(h + 9) != 1 {
        dd_fail(5, 3);
    }
    if load8(h + 10) != 0 || load8(h + 11) != 0 {
        dd_fail(6, 3);
    }
    let pairs = dd_get_be64(h + 32);
    if pairs == 0 {
        dd_fail(7, 3);
    }
    if dd_set_get(h + 12) == 0 {
        dd_fail_hex(10, h + 12, 20, 3);
    }
    return pairs;
}

// Walks every block header (pread) and checks the whole dump as
// format.rs's read_dump and import.rs's account check would, before
// anything is written. Returns the pair count; blocks in dd_blocks.
fn dd_sb_validate(fd: u64, size: u64) -> u64 {
    let off = 0;
    let pairs = 0;
    let blocks = 0;
    // every block moves off past at least its 40-byte header
    while blocks < 4294967296 && off < size fuel 4294967296 {
        let rest0 = size - off;
        if rest0 < 40 {
            dd_fail(3, 3);
        }
        if dd_pread(fd, bufaddr(dd_x), 40, off) != 40 {
            dd_fail(3, 3);
        }
        let p = dd_check_header(bufaddr(dd_x));
        let rest = rest0 - 40;
        if p > rest / 64 {
            dd_fail(8, 3);
        }
        // p * 64 <= rest: the block ends inside the dump
        off = wadd(wadd(off, 40), wmul(p, 64));
        pairs = wadd(pairs, p);
        blocks = blocks + 1;
    }
    if blocks == 0 || off < size {
        dd_fail(9, 3);
    }
    dd_blocks = blocks;
    return pairs;
}

var dd_rb: u64;              // 0 or DD_RBUF bytes (dd_rbp)
@range(DD_RBUF) var dd_rpos: u64;
@range(DD_RBUF) var dd_rend: u64;
var dd_rfd: u64;

@span(return, DD_RBUF) fn dd_rbp() -> u64 {
    if dd_rb == 0 {
        exit(70);
    }
    return dd_rb;
}

// The unread bytes: dd_rend - dd_rpos.
fn dd_rleft() -> u64 {
    let pos = dd_rpos;
    let end = dd_rend;
    if pos > end {
        exit(70);
    }
    return end - pos;
}

// At least n bytes at dd_rb + dd_rpos (moves the tail down and reads more).
@pre(n <= 64) fn dd_fill(n: u64) -> u64 {
    let left = dd_rleft();
    if left >= n {
        return 1;
    }
    let rb = dd_rbp();
    let pos = dd_rpos;
    if pos > 0 {
        // dst below src: rlp_copy's ascending copy keeps the tail intact
        rlp_copy(mpt_sl(rb, DD_RBUF, 0, left), mpt_sl(rb, DD_RBUF, pos, left), left);
        dd_rpos = 0;
        dd_rend = left;
    }
    let t = 0;
    while t < 4294967296 && dd_rend < n fuel 4294967296 {
        t = t + 1;
        let have = dd_rend;
        let room = DD_RBUF - have;
        let r = dd_sys_read(dd_rfd, mpt_sl(rb, DD_RBUF, have, room), room);
        if r == 0 {
            return 0;
        }
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                return 0;
            }
        } else {
            if r > room {
                exit(70);
            }
            dd_rend = DD_RBUF - (room - r);
        }
    }
    if dd_rend < n {
        return 0;
    }
    return 1;
}

// The next block's header at the read position: its account in dd_cur and
// its pair count (the position moves past it).
fn dd_sb_header() -> u64 {
    if dd_fill(40) == 0 {
        dd_fail(3, 3);
    }
    let h = mpt_sl(dd_rbp(), DD_RBUF, dd_rpos, 40);
    let left = dd_check_header(h);
    rlp_copy(bufaddr(dd_cur), h + 12, 20);
    let pos = dd_rpos;
    if pos > DD_RBUF - 40 {
        exit(70);
    }
    dd_rpos = pos + 40;
    return left;
}

// How many of a block's left pairs are buffered (at least one; reads more).
fn dd_sb_run(left: u64) -> u64 {
    if dd_fill(64) == 0 {
        dd_fail(8, 3);
    }
    let k = dd_rleft() / 64;
    if k > left {
        k = left;
    }
    return k;
}

// Pair j of the k buffered pairs at the read position.
@span(return, 64) fn dd_sb_pair(j: u64) -> u64 {
    if j >= DD_RBUF / 64 {
        exit(70);
    }
    return mpt_sl(dd_rbp(), DD_RBUF, dd_rpos + j * 64, 64);
}

// Moves the read position past k pairs.
fn dd_sb_skip(k: u64) -> u64 {
    let left = dd_rleft();
    if k > left / 64 || k > DD_RBUF / 64 {
        exit(70);
    }
    let room = DD_RBUF - dd_rpos;
    let adv = k * 64;
    if adv > room {
        exit(70);
    }
    dd_rpos = DD_RBUF - (room - adv);
    return 0;
}

// ---- keys the dump repeats (RUST_SEMANTICS.md 3.1) ----
// Rust's ETL keeps the numerically larger value of a key the dump repeats;
// the engine's bulk keeps the last put. While streaming, a blocked Bloom
// filter (DD_BF_BITS bits per pair, 6 bits in one 64-byte block) flags each
// non-genesis key that may have been put before, and the flagged keys go to
// an exact table (dd_dk, DD_GS_E entries). When any key is flagged, a second
// pass over the dump raises each flagged key's value to its largest and puts
// it again after the stream, so the engine's last put is the largest value
// (false positives put their one value again). Generated dumps repeat no key:
// the second pass then costs one more read of the dump and a lookup per pair
// for the filter's false positives (about 0.1%).

const DD_BF_BITS = 16;
const DD_PAIRS_MAX = 1099511627776;   // 64 TiB of pairs

var dd_bf: u64;              // 0 or dd_bf_blocks blocks of 64 bytes
var dd_bf_blocks: u64;
var dd_bf_mask: u64;
var dd_dk: u64;              // 0 or dd_dk_cap entries (dd_dke)
@range(DD_GS_MAXE) var dd_dk_cap: u64;
@range(DD_GS_MAXE) var dd_dk_n: u64;
var dd_dk_old: u64;          // the table dd_dk_grow rehashes from
var dd_dk_ocap: u64;

@trusted("dd_bf maps dd_bf_blocks blocks of 64 bytes (dd_bf_alloc); b < dd_bf_blocks is checked (halts otherwise)") @span(return, 64) fn dd_bfb(b: u64) -> u64 {
    if dd_bf == 0 || b >= dd_bf_blocks {
        exit(70);
    }
    return dd_bf + b * 64;
}

// Entry i of the flagged table (old = 1: the one dd_dk_grow rehashes from).
@trusted("dd_dk maps dd_dk_cap and dd_dk_old dd_dk_ocap entries of DD_GS_E bytes (dd_dk_alloc, dd_dk_grow); i is checked against that count (halts otherwise)") @span(return, DD_GS_E) fn dd_dke(old: u64, i: u64) -> u64 {
    if old == 1 {
        if dd_dk_old == 0 || i >= dd_dk_ocap {
            exit(70);
        }
        return dd_dk_old + i * DD_GS_E;
    }
    if dd_dk == 0 || i >= dd_dk_cap {
        exit(70);
    }
    return dd_dk + i * DD_GS_E;
}

@trusted("raw syscall: munmap of dd_dk_old's dd_dk_ocap entries, which nothing reads after dd_dk_grow") fn dd_dk_free() -> u64 {
    syscall6(11, dd_dk_old, dd_dk_ocap * DD_GS_E, 0, 0, 0, 0);
    dd_dk_old = 0;
    dd_dk_ocap = 0;
    return 0;
}

// A fresh flagged table of cap entries (a power of two).
fn dd_dk_alloc(cap: u64) -> u64 {
    if cap < 1024 || cap > DD_GS_MAXE {
        exit(60);
    }
    dd_dk = mpt_block(cap * DD_GS_E, 1);
    dd_dk_cap = cap;
    dd_dk_n = 0;
    return 0;
}

fn dd_bf_alloc(pairs: u64) -> u64 {
    if pairs > DD_PAIRS_MAX {
        exit(60);
    }
    // the smallest power of two from 1024 with 512 bits per block
    let need = pairs * DD_BF_BITS / 512;
    let sh = 10;
    while sh < 40 && (1 << sh) < need fuel 40 {
        sh = sh + 1;
    }
    let blocks = 1 << sh;
    if blocks > DD_PAIRS_MAX {
        exit(60);
    }
    dd_bf = mpt_block(blocks * 64, 1);
    dd_bf_blocks = blocks;
    dd_bf_mask = blocks - 1;
    dd_dk_alloc(1024);
    return 0;
}

// Adds (addr, slot) to the filter; 1 when it may have been added before.
@span(addr, 20, slot, 32) fn dd_bf_add(addr: u64, slot: u64) -> u64 {
    let h = dd_gs_hash(addr, slot);
    let b = dd_bfb(h & dd_bf_mask);
    let g = wmul(h ^ (h >> 29), 13787848793156543929);
    let seen = 1;
    let i = 0;
    while i < 6 fuel 8 {
        let bit = (g >> (55 - 9 * i)) & 511;
        let w = mpt_sl(b, 64, (bit >> 6) * 8, 8);
        let m = 1 << (bit & 63);
        let x = load64(w);
        if (x & m) == 0 {
            seen = 0;
            store64(w, x | m);
        }
        i = i + 1;
    }
    return seen;
}

// The flagged table's entry of (addr, slot), or the empty entry where it
// goes, as its index + 1.
@span(addr, 20, slot, 32) fn dd_dk_slot(addr: u64, slot: u64) -> u64 {
    let cap = dd_dk_cap;
    if cap == 0 {
        exit(60);
    }
    let m = cap - 1;
    let i = dd_gs_hash(addr, slot) & m;
    let k = 0;
    while k < cap fuel DD_GS_MAXE {
        let e = dd_dke(0, i);
        if load64(e) == 0 {
            return i + 1;
        }
        if eng_eq(e + 32, slot, 32) == 1 && eng_eq(e + 8, addr, 20) == 1 {
            return i + 1;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(60);
    return 0;
}

// Claims the empty entry e for (addr, slot).
@span(e, DD_GS_E, addr, 20, slot, 32) fn dd_dk_claim(e: u64, addr: u64, slot: u64) -> u64 {
    let n = dd_dk_n;
    if n >= dd_dk_cap / 4 * 3 {
        exit(60);
    }
    store64(e, 1);
    rlp_copy(e + 8, addr, 20);
    rlp_copy(e + 32, slot, 32);
    dd_dk_n = n + 1;
    return 0;
}

// Doubles the flagged table, rehashing its entries.
fn dd_dk_grow() -> u64 {
    let oc = dd_dk_cap;
    if oc > DD_GS_MAXE / 2 {
        exit(60);
    }
    dd_dk_old = dd_dk;
    dd_dk_ocap = oc;
    dd_dk_alloc(oc * 2);
    let i = 0;
    while i < oc fuel DD_GS_MAXE {
        let e = dd_dke(1, i);
        if load64(e) != 0 {
            let j = dd_dk_slot(e + 8, e + 32);
            if j == 0 {
                exit(60);
            }
            let f = dd_dke(0, j - 1);
            dd_dk_claim(f, e + 8, e + 32);
            rlp_copy(f + 64, e + 64, 32);
        }
        i = i + 1;
    }
    dd_dk_free();
    return 0;
}

// The flagged entry of (addr, slot) as its index + 1; a new one when
// create = 1; 0 when absent.
@span(addr, 20, slot, 32) fn dd_dk_find(addr: u64, slot: u64, create: u64) -> u64 {
    if create == 1 && dd_dk_n >= dd_dk_cap / 4 * 3 {
        dd_dk_grow();
    }
    let j = dd_dk_slot(addr, slot);
    if j == 0 {
        exit(60);
    }
    let e = dd_dke(0, j - 1);
    if load64(e) == 0 {
        if create == 0 {
            return 0;
        }
        dd_dk_claim(e, addr, slot);
    }
    return j;
}

// Raises the flagged entry of dd_cur's pair p (if any) to p's value.
@span(p, 64) fn dd_dk_raise(p: u64) -> u64 {
    let f = dd_dk_find(bufaddr(dd_cur), p, 0);
    if f == 0 {
        return 0;
    }
    let e = dd_dke(0, f - 1);
    if dd_cmp(p + 32, e + 64, 32) == 2 {
        rlp_copy(e + 64, p + 32, 32);
    }
    return 1;
}

// Puts every flagged entry again.
fn dd_dk_flush() -> u64 {
    let i = 0;
    let cap = dd_dk_cap;
    while i < cap fuel DD_GS_MAXE {
        let e = dd_dke(0, i);
        if load64(e) != 0 {
            eng_bulk_slot(e + 8, e + 32, e + 64);
        }
        i = i + 1;
    }
    return 0;
}

// The second pass: each flagged key's largest dump value, put again.
fn dd_sb_redo(fd: u64) -> u64 {
    if dd_dk_n == 0 {
        return 0;
    }
    dd_sys_rewind(fd);
    dd_rfd = fd;
    dd_rpos = 0;
    dd_rend = 0;
    let t = 0;
    while t < 4294967296 && dd_fill(1) == 1 fuel 4294967296 {
        t = t + 1;
        let left = dd_sb_header();
        let u = 0;
        while u < DD_PAIRS_MAX && left > 0 fuel DD_PAIRS_MAX {
            u = u + 1;
            let k = dd_sb_run(left);
            let j = 0;
            while j < k fuel 262144 {
                let p = dd_sb_pair(j);
                if eng_is0(p + 32, 32) == 0 {
                    dd_dk_raise(p);
                }
                j = j + 1;
            }
            dd_sb_skip(k);
            if k > left {
                exit(70);
            }
            left = left - k;
        }
    }
    dd_dk_flush();
    return dd_dk_n;
}

// Streams the (validated) dump into eng_bulk_slot; returns non-zero entries.
fn dd_sb_stream(fd: u64) -> u64 {
    if dd_rb == 0 {
        dd_rb = mpt_block(DD_RBUF, 1);
    }
    dd_rfd = fd;
    dd_rpos = 0;
    dd_rend = 0;
    let entries = 0;
    let t = 0;
    while t < 4294967296 && dd_fill(1) == 1 fuel 4294967296 {
        t = t + 1;
        let left = dd_sb_header();
        let gst = dd_set_has_storage(bufaddr(dd_cur));
        let u = 0;
        while u < DD_PAIRS_MAX && left > 0 fuel DD_PAIRS_MAX {
            u = u + 1;
            let k = dd_sb_run(left);
            let j = 0;
            while j < k fuel 262144 {
                let p = dd_sb_pair(j);
                if eng_is0(p + 32, 32) == 0 {
                    entries = wadd(entries, 1);
                    let g = 0;
                    if gst == 1 {
                        g = dd_gs_find(bufaddr(dd_cur), p, 0);
                    }
                    if g == 0 {
                        eng_bulk_slot(bufaddr(dd_cur), p, p + 32);
                        if dd_bf_add(bufaddr(dd_cur), p) == 1 {
                            dd_dk_find(bufaddr(dd_cur), p, 1);
                        }
                    } else {
                        dd_gs_hits = wadd(dd_gs_hits, 1);
                        let e = dd_gse(g - 1);
                        if dd_cmp(p + 32, e + 64, 32) == 2 {
                            rlp_copy(e + 64, p + 32, 32);
                        }
                    }
                }
                j = j + 1;
            }
            dd_sb_skip(k);
            if k > left {
                exit(70);
            }
            left = left - k;
        }
    }
    return entries;
}

fn dd_peak_rss_kib() -> u64 {
    let fd = dd_sys_open_ro(bufaddr(dd_procst));
    if slt(fd, 0) == 1 {
        return 0;
    }
    let n = dd_sys_read(fd, bufaddr(dd_x), 8000);
    dd_sys_close(fd);
    if slt(n, 1) == 1 || n > 8000 {
        return 0;
    }
    let i = 0;
    while i < 8000 && i + 6 < n fuel 8000 {
        if eng_eq(bufaddr(dd_x) + i, bufaddr(dd_hwm), 6) == 1 {
            let p = i + 6;
            let v = 0;
            while p < 8000 && p < n fuel 8000 {
                let c = load8(bufaddr(dd_x) + p);
                if c >= '0' && c <= '9' {
                    v = wadd(wmul(v, 10), c - '0');
                } else if c != ' ' && c != 9 {
                    break;
                }
                p = p + 1;
            }
            return v;
        }
        i = i + 1;
    }
    return 0;
}

var dd_procst: [u8; 4200] = "/proc/self/status";
var dd_kredo: [u8; 16] = " redo=";
var dd_kflag: [u8; 16] = " flagged=";
var dd_hwm: [u8; 8] = "VmHWM:";

// The NUL-terminated string in the 16-byte s.
@span(s, 16) fn dd_puts(s: u64) -> u64 {
    let i = 0;
    while i < 16 && load8(s + i) != 0 fuel 16 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

@span(dump, 4200) fn dd_cmd_import(path: u64, dump: u64, ram_mib: u64) -> u64 {
    // size the arena from the dump (64 B per entry) before any allocation
    let sfd = dd_sys_open_ro(dump);
    let est = 0;
    if slt(sfd, 0) == 0 {
        est = dd_sys_fsize(sfd) / 64;
        dd_sys_close(sfd);
    }
    dd_bulk_config(ram_mib, est + 1048576);
    dd_init();
    let t0 = dd_now_ms();
    dd_read_stdin();
    dd_gen(0);
    dd_gs_alloc(wadd(dd_gslots, 1));
    dd_gen(DD_GEN_SET | DD_GEN_GS);
    let fd = dd_sys_open_ro(dump);
    if slt(fd, 0) == 1 {
        dd_fail(2, 3);
    }
    let size = dd_sys_fsize(fd);
    let pairs = dd_sb_validate(fd, size);
    let blocks = dd_blocks;
    let t1 = dd_now_ms();
    eng_bulk_begin(path, wadd(wadd(pairs, dd_gslots), 1));
    dd_bf_alloc(pairs);
    let entries = dd_sb_stream(fd);
    let t15 = dd_now_ms();
    let flagged = dd_sb_redo(fd);
    dd_sys_close(fd);
    let t2 = dd_now_ms();
    // genesis after the dump (import.rs appends genesis storage after it)
    dd_gen(DD_GEN_SR | DD_GEN_BULK);
    dd_meta_build(entries, pairs, size, 1);
    let rc = eng_bulk_finish(bufaddr(dd_meta), DD_META_LEN, bufaddr(dd_root));
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_close();
    let t3 = dd_now_ms();
    let ms = wsub(t3, t0);
    put('i');
    put('m');
    put('p');
    put('o');
    put('r');
    put('t');
    dd_kv(6);
    put_num(blocks);
    dd_kv(7);
    put_num(pairs);
    dd_kv(8);
    put_num(entries);
    dd_kv(9);
    put_num(size);
    dd_kv(5);
    dd_put_ms(ms);
    dd_kv(10);
    if ms == 0 {
        ms = 1;
    }
    put_num(wmul(entries, 1000) / ms);
    dd_kv(17);
    put_num(dd_gs_hits);
    dd_kv(11);
    put_num(dd_peak_rss_kib());
    dd_kv(3);
    dd_put0x(bufaddr(dd_aroot), 32);
    dd_kv(4);
    dd_put0x(bufaddr(dd_root), 32);
    put('\n');
    put('i');
    put('m');
    put('p');
    put('o');
    put('r');
    put('t');
    put('_');
    put('m');
    put('s');
    put(' ');
    put('v');
    put('a');
    put('l');
    put('i');
    put('d');
    put('a');
    put('t');
    put('e');
    put('=');
    put_num(wsub(t1, t0));
    put(' ');
    put('s');
    put('t');
    put('r');
    put('e');
    put('a');
    put('m');
    put('=');
    put_num(wsub(t15, t1));
    dd_puts(bufaddr(dd_kredo));
    put_num(wsub(t2, t15));
    dd_puts(bufaddr(dd_kflag));
    put_num(flagged);
    put(' ');
    put('f');
    put('i');
    put('n');
    put('i');
    put('s');
    put('h');
    put('=');
    put_num(wsub(t3, t2));
    put('\n');
    flush();
    return 0;
}
