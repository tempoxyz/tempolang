// The validator's block store: an append-only file of finalized blocks, each
// with its finalization certificate's bytes (commonware Finalization: the
// proposal and the recovered signatures, without the Certificate enum tag)
// when the validator holds one, indexed in memory by height and by digest.
// Build after net/sock.tl. Names bs_.
//
// Record (little-endian), BS_HDR bytes of header then the body:
//   0  u32 magic "TLBS"      4  u32 certlen      8  u32 blocklen
//   12 u32 0                 16 u64 height       24 digest[32]
//   56 u64 FNV-1a 64 of header[0..56) and the body
//   body = cert (certlen bytes) || block (blocklen bytes)
// A later record for a height or a digest supersedes an earlier one (a block
// stored first without its certificate, then with it).
//
// Index: open-addressing hash tables (height -> entry, digest -> entry),
// never a scan over all heights. At most bs_cap entries are indexed: when it
// is full the older half is dropped from the index (the records stay in the
// file; a restart indexes the newest ones again), so memory is bounded by
// the capacity given to bs_open.
//
//   bs_open(path, cap) -> 1 ok     opens (creates) the file and re-indexes
//                                  it: a torn tail (a short header, a short
//                                  body, or a bad checksum on the last
//                                  record) is truncated away
//   bs_put(h, d, c, cl, b, bl)     appends block b (bl bytes, digest d,
//                                  height h) with certificate c (cl bytes, 0
//                                  none); 1 stored, 0 already held as well
//                                  (same height and digest, with a
//                                  certificate when this one has one) or
//                                  refused
//   bs_by_height(h) / bs_by_dig(d) entry index or U64_ALL
//   bs_read(e, dst) -> 1 ok        the entry's record at dst (header, then
//                                  the body at dst + BS_HDR), checksum
//                                  verified; bs_cl, bs_bl its lengths
//   bs_ecl(e) / bs_ebl(e) / bs_eh(e)  an entry's certificate and block
//                                  lengths and height
//   bs_sync()                      fdatasync
// bs_n entries indexed, bs_size the file's length, bs_trunc the bytes cut
// off a torn tail at open, bs_puts records appended since.

const BS_HDR = 64;
const BS_MAGIC = 1396855892;
const BS_CMAX = 1024;
const BS_BMAX = 131072;
const BS_FNV0 = 14695981039346656037;
const BS_FNVP = 1099511628211;
const BS_GOLD = 11400714819323198485;

var bs_fd: u64;
var bs_cap: u64;
var bs_n: u64;
var bs_size: u64;
var bs_trunc: u64;
var bs_puts: u64;
var bs_cl: u64;
var bs_bl: u64;
var bs_hmask: u64;
var bs_hbits: u64;
// entries
var bs_eht: u64;
var bs_eoff: u64;
var bs_elen: u64;
var bs_edig: u64;
// hash tables: entry index + 1, 0 empty
var bs_th: u64;
var bs_td: u64;
var bs_hdr: u64;
var bs_wbuf: u64;

fn bs_cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return n;
}

fn bs_eq32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn bs_put32(a: u64, v: u64) -> u64 {
    store8(a, v & 255);
    store8(a + 1, (v >> 8) & 255);
    store8(a + 2, (v >> 16) & 255);
    store8(a + 3, (v >> 24) & 255);
    return 4;
}

fn bs_get32(a: u64) -> u64 {
    return load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
}

fn bs_put64(a: u64, v: u64) -> u64 {
    bs_put32(a, v & 4294967295);
    bs_put32(a + 4, v >> 32);
    return 8;
}

fn bs_get64(a: u64) -> u64 {
    return bs_get32(a) | (bs_get32(a + 4) << 32);
}

fn bs_fnv(h: u64, a: u64, n: u64) -> u64 {
    let x = h;
    let i = 0;
    while i < n fuel 4294967296 {
        x = wmul(x ^ load8(a + i), BS_FNVP);
        i = i + 1;
    }
    return x;
}

// Checksum of a record at r (header, then body bytes of body).
fn bs_sum(r: u64, body: u64) -> u64 {
    return bs_fnv(bs_fnv(BS_FNV0, r, 56), r + BS_HDR, body);
}

// --- index -----------------------------------------------------------------------

fn bs_hh(h: u64) -> u64 {
    return wmul(h, BS_GOLD) >> (64 - bs_hbits);
}

fn bs_hd(d: u64) -> u64 {
    return bs_get64(d) & bs_hmask;
}

fn bs_eh(e: u64) -> u64 {
    return load64(bs_eht + 8 * e);
}

fn bs_ecl(e: u64) -> u64 {
    return load64(bs_elen + 8 * e) >> 32;
}

fn bs_ebl(e: u64) -> u64 {
    return load64(bs_elen + 8 * e) & 4294967295;
}

fn bs_by_height(h: u64) -> u64 {
    if bs_cap == 0 {
        return U64_ALL;
    }
    let s = bs_hh(h);
    while 1 == 1 fuel 4294967296 {
        let v = load64(bs_th + 8 * s);
        if v == 0 {
            return U64_ALL;
        }
        if bs_eh(v - 1) == h {
            return v - 1;
        }
        s = (s + 1) & bs_hmask;
    }
    return U64_ALL;
}

fn bs_by_dig(d: u64) -> u64 {
    if bs_cap == 0 {
        return U64_ALL;
    }
    let s = bs_hd(d);
    while 1 == 1 fuel 4294967296 {
        let v = load64(bs_td + 8 * s);
        if v == 0 {
            return U64_ALL;
        }
        if bs_eq32(bs_edig + 32 * (v - 1), d) == 1 {
            return v - 1;
        }
        s = (s + 1) & bs_hmask;
    }
    return U64_ALL;
}

// Point the height and digest slots of entry e at it (a later entry for the
// same key replaces the earlier one).
fn bs_link(e: u64) -> u64 {
    let h = bs_eh(e);
    let s = bs_hh(h);
    while 1 == 1 fuel 4294967296 {
        let v = load64(bs_th + 8 * s);
        if v == 0 || bs_eh(v - 1) == h {
            store64(bs_th + 8 * s, e + 1);
            break;
        }
        s = (s + 1) & bs_hmask;
    }
    let d = bs_edig + 32 * e;
    s = bs_hd(d);
    while 1 == 1 fuel 4294967296 {
        let v = load64(bs_td + 8 * s);
        if v == 0 || bs_eq32(bs_edig + 32 * (v - 1), d) == 1 {
            store64(bs_td + 8 * s, e + 1);
            break;
        }
        s = (s + 1) & bs_hmask;
    }
    return 0;
}

fn bs_clear_tables() -> u64 {
    let i = 0;
    while i <= bs_hmask fuel 4294967296 {
        store64(bs_th + 8 * i, 0);
        store64(bs_td + 8 * i, 0);
        i = i + 1;
    }
    return 0;
}

// Keep the newer half of the entries (append order) and rebuild the tables.
fn bs_prune() -> u64 {
    let keep = bs_cap / 2;
    let from = bs_n - keep;
    let i = 0;
    while i < keep fuel 4294967296 {
        store64(bs_eht + 8 * i, load64(bs_eht + 8 * (from + i)));
        store64(bs_eoff + 8 * i, load64(bs_eoff + 8 * (from + i)));
        store64(bs_elen + 8 * i, load64(bs_elen + 8 * (from + i)));
        bs_cpy(bs_edig + 32 * i, bs_edig + 32 * (from + i), 32);
        i = i + 1;
    }
    bs_n = keep;
    bs_clear_tables();
    i = 0;
    while i < bs_n fuel 4294967296 {
        bs_link(i);
        i = i + 1;
    }
    return 0;
}

// Index the record whose header is at hdr, stored at file offset off.
fn bs_index(hdr: u64, off: u64) -> u64 {
    if bs_n == bs_cap {
        bs_prune();
    }
    let e = bs_n;
    bs_n = bs_n + 1;
    store64(bs_eht + 8 * e, bs_get64(hdr + 16));
    store64(bs_eoff + 8 * e, off);
    store64(bs_elen + 8 * e, (bs_get32(hdr + 4) << 32) | bs_get32(hdr + 8));
    bs_cpy(bs_edig + 32 * e, hdr + 24, 32);
    bs_link(e);
    return e;
}

// --- file ------------------------------------------------------------------------

fn bs_pread(dst: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel 1048576 {
        let r = syscall6(17, bs_fd, dst + k, n - k, off + k, 0, 0);
        if sk_bad(r) || r == 0 {
            return 0;
        }
        k = k + r;
    }
    return 1;
}

fn bs_pwrite(src: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel 1048576 {
        let r = syscall6(18, bs_fd, src + k, n - k, off + k, 0, 0);
        if sk_bad(r) || r == 0 {
            return 0;
        }
        k = k + r;
    }
    return 1;
}

// A plausible header at hdr for a record at off in a file of size bytes:
// the record's total length, else 0.
fn bs_hdr_ok(hdr: u64, off: u64, size: u64) -> u64 {
    if bs_get32(hdr) != BS_MAGIC || bs_get32(hdr + 12) != 0 {
        return 0;
    }
    let cl = bs_get32(hdr + 4);
    let bl = bs_get32(hdr + 8);
    if cl > BS_CMAX || bl == 0 || bl > BS_BMAX {
        return 0;
    }
    let len = BS_HDR + cl + bl;
    if off + len > size {
        return 0;
    }
    return len;
}

fn bs_open(path: u64, cap: u64) -> u64 {
    bs_hbits = 1;
    while (1 << bs_hbits) < 2 * cap fuel 40 {
        bs_hbits = bs_hbits + 1;
    }
    let hs = 1 << bs_hbits;
    bs_hmask = hs - 1;
    bs_cap = cap;
    bs_n = 0;
    bs_trunc = 0;
    bs_puts = 0;
    bs_eht = arena_alloc(8 * cap);
    bs_eoff = arena_alloc(8 * cap);
    bs_elen = arena_alloc(8 * cap);
    bs_edig = arena_alloc(32 * cap);
    bs_th = arena_alloc(8 * hs);
    bs_td = arena_alloc(8 * hs);
    bs_hdr = arena_alloc(BS_HDR);
    bs_wbuf = arena_alloc(BS_HDR + BS_CMAX + BS_BMAX);
    bs_clear_tables();
    // O_RDWR | O_CREAT
    let fd = syscall6(SYS_OPEN, path, 66, 420, 0, 0, 0);
    if sk_bad(fd) {
        bs_cap = 0;
        return 0;
    }
    bs_fd = fd;
    // lseek(fd, 0, SEEK_END)
    let size = syscall6(8, fd, 0, 2, 0, 0, 0);
    if sk_bad(size) {
        size = 0;
    }
    // pass 1: the end of the last whole record, and where that record starts
    let off = 0;
    let last = U64_ALL;
    while off + BS_HDR <= size fuel 4294967296 {
        if bs_pread(bs_hdr, BS_HDR, off) == 0 {
            break;
        }
        let len = bs_hdr_ok(bs_hdr, off, size);
        if len == 0 {
            break;
        }
        last = off;
        off = off + len;
    }
    // the last record's checksum (a crash can leave its body unwritten)
    if last != U64_ALL {
        bs_pread(bs_hdr, BS_HDR, last);
        let len = BS_HDR + bs_get32(bs_hdr + 4) + bs_get32(bs_hdr + 8);
        if bs_pread(bs_wbuf, len, last) == 0 || bs_sum(bs_wbuf, len - BS_HDR) != bs_get64(bs_wbuf + 56) {
            off = last;
        }
    }
    if off < size {
        bs_trunc = size - off;
        // ftruncate
        syscall6(77, fd, off, 0, 0, 0, 0);
    }
    bs_size = off;
    // pass 2: index
    let p = 0;
    while p < bs_size fuel 4294967296 {
        bs_pread(bs_hdr, BS_HDR, p);
        bs_index(bs_hdr, p);
        p = p + BS_HDR + bs_get32(bs_hdr + 4) + bs_get32(bs_hdr + 8);
    }
    return 1;
}

fn bs_put(h: u64, d: u64, c: u64, cl: u64, b: u64, bl: u64) -> u64 {
    if bs_cap == 0 || cl > BS_CMAX || bl == 0 || bl > BS_BMAX {
        return 0;
    }
    let e = bs_by_height(h);
    if e != U64_ALL && bs_eq32(bs_edig + 32 * e, d) == 1 && (cl == 0 || bs_ecl(e) != 0) {
        return 0;
    }
    let r = bs_wbuf;
    bs_put32(r, BS_MAGIC);
    bs_put32(r + 4, cl);
    bs_put32(r + 8, bl);
    bs_put32(r + 12, 0);
    bs_put64(r + 16, h);
    bs_cpy(r + 24, d, 32);
    bs_cpy(r + BS_HDR, c, cl);
    bs_cpy(r + BS_HDR + cl, b, bl);
    bs_put64(r + 56, bs_sum(r, cl + bl));
    let len = BS_HDR + cl + bl;
    if bs_pwrite(r, len, bs_size) == 0 {
        // a partial record is cut off at the next open
        return 0;
    }
    bs_index(r, bs_size);
    bs_size = bs_size + len;
    bs_puts = bs_puts + 1;
    return 1;
}

fn bs_read(e: u64, dst: u64) -> u64 {
    let len = BS_HDR + bs_ecl(e) + bs_ebl(e);
    if bs_pread(dst, len, load64(bs_eoff + 8 * e)) == 0 {
        return 0;
    }
    bs_cl = bs_get32(dst + 4);
    bs_bl = bs_get32(dst + 8);
    if bs_get32(dst) != BS_MAGIC || bs_cl != bs_ecl(e) || bs_bl != bs_ebl(e) {
        return 0;
    }
    if bs_sum(dst, bs_cl + bs_bl) != bs_get64(dst + 56) {
        return 0;
    }
    return 1;
}

fn bs_sync() -> u64 {
    if bs_fd != 0 {
        syscall6(75, bs_fd, 0, 0, 0, 0, 0);
    }
    return 0;
}
@legacy;
