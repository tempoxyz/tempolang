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
// BS_HDR + BS_CMAX + BS_BMAX: the largest record, the size of bs_wbuf
const BS_RMAX = 132160;
// BS_CMAX + BS_BMAX: the largest body
const BS_BODYMAX = 132096;
const BS_FNV0 = 14695981039346656037;
const BS_FNVP = 1099511628211;
const BS_GOLD = 11400714819323198485;
// The largest capacity bs_open takes (2^39; a larger one could not be
// allocated) and so the largest hash table (2^40 slots).
const BS_CAPMAX = 549755813888;
const BS_HSMAX = 1099511627776;
const BS_HMMAX = 1099511627775;
// No file offset reaches 2^62 (lseek returns below 2^63).
const BS_FMAX = 4611686018427387904;
// The old record scans' fuel.
const BS_SCAN = 4294967296;

var bs_fd: u64;
@range(549755813888) var bs_cap: u64;
@range(549755813888) var bs_n: u64;
var bs_size: u64;
var bs_trunc: u64;
var bs_puts: u64;
var bs_cl: u64;
var bs_bl: u64;
@range(1099511627775) var bs_hmask: u64;
@range(1099511627776) var bs_hs: u64;
@range(40) var bs_hbits: u64;
// entries: spans of bs_cap words (bs_edig: bs_cap digests of 32 bytes)
var bs_eht: u64;
var bs_eoff: u64;
var bs_elen: u64;
var bs_edig: u64;
// hash tables: spans of bs_hs words, entry index + 1, 0 empty
var bs_th: u64;
var bs_td: u64;
var bs_hdr: u64;
var bs_wbuf: u64;

// Getters for the spans bs_open maps (each global's only assignment is that
// mapping); a word-table getter halts unless n is the table's current length.
@trusted("bs_eht is the bs_cap-word mem_alloc64(cap) span bs_open made when it set bs_cap = cap (its only assignment); halts unless n == bs_cap and it is mapped") @span(return, n) fn bs_g_eht(n: u64) -> u64 {
    if n != bs_cap || bs_eht == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_eht;
}

@trusted("bs_eoff is the bs_cap-word mem_alloc64(cap) span bs_open made when it set bs_cap = cap (its only assignment); halts unless n == bs_cap and it is mapped") @span(return, n) fn bs_g_eoff(n: u64) -> u64 {
    if n != bs_cap || bs_eoff == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_eoff;
}

@trusted("bs_elen is the bs_cap-word mem_alloc64(cap) span bs_open made when it set bs_cap = cap (its only assignment); halts unless n == bs_cap and it is mapped") @span(return, n) fn bs_g_elen(n: u64) -> u64 {
    if n != bs_cap || bs_elen == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_elen;
}

@trusted("bs_th is the bs_hs-word mem_alloc64(hs) span bs_open made when it set bs_hs = hs (its only assignment); halts unless n == bs_hs and it is mapped") @span(return, n) fn bs_g_th(n: u64) -> u64 {
    if n != bs_hs || bs_th == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_th;
}

@trusted("bs_td is the bs_hs-word mem_alloc64(hs) span bs_open made when it set bs_hs = hs (its only assignment); halts unless n == bs_hs and it is mapped") @span(return, n) fn bs_g_td(n: u64) -> u64 {
    if n != bs_hs || bs_td == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_td;
}

@trusted("bs_hdr is 0 or the BS_HDR-byte mem_alloc8 span bs_open made (its only assignment); halts on 0") @span(return, BS_HDR) fn bs_g_hdr() -> u64 {
    if bs_hdr == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_hdr;
}

@trusted("bs_wbuf is 0 or the BS_RMAX-byte mem_alloc8 span bs_open made (its only assignment); halts on 0") @span(return, BS_RMAX) fn bs_g_wbuf() -> u64 {
    if bs_wbuf == 0 {
        rt_fatal(70);
        return 0;
    }
    return bs_wbuf;
}

@span(dst, n, src, n) @pre(n <= 132096) fn bs_cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        mem_st8(dst, n, i, mem_ld8(src, n, i) & 255);
        i = i + 1;
    }
    return n;
}

@span(a, 32, b, 32) fn bs_eq32(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        if mem_ld8(a, 32, i) != mem_ld8(b, 32, i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@span(a, 4) fn bs_put32(a: u64, v: u64) -> u64 {
    mem_st8(a, 4, 0, v & 255);
    mem_st8(a, 4, 1, (v >> 8) & 255);
    mem_st8(a, 4, 2, (v >> 16) & 255);
    mem_st8(a, 4, 3, (v >> 24) & 255);
    return 4;
}

@span(a, 4) fn bs_get32(a: u64) -> u64 {
    return mem_ld8(a, 4, 0) | (mem_ld8(a, 4, 1) << 8) | (mem_ld8(a, 4, 2) << 16) | (mem_ld8(a, 4, 3) << 24);
}

@span(a, 8) fn bs_put64(a: u64, v: u64) -> u64 {
    bs_put32(a, v & 4294967295);
    bs_put32(a + 4, v >> 32);
    return 8;
}

@span(a, 8) fn bs_get64(a: u64) -> u64 {
    return bs_get32(a) | (bs_get32(a + 4) << 32);
}

@span(a, n) @pre(n <= 132096) fn bs_fnv(h: u64, a: u64, n: u64) -> u64 {
    let x = h;
    let i = 0;
    while i < n fuel 4294967296 {
        x = wmul(x ^ mem_ld8(a, n, i), BS_FNVP);
        i = i + 1;
    }
    return x;
}

// Checksum of a record at r (header, then body bytes of body).
@span(r, BS_RMAX) @pre(body <= 132096) fn bs_sum(r: u64, body: u64) -> u64 {
    return bs_fnv(bs_fnv(BS_FNV0, r, 56), r + BS_HDR, body);
}

// --- index -----------------------------------------------------------------------

fn bs_hh(h: u64) -> u64 {
    let hb = bs_hbits;
    if hb == 0 {
        // the shift by 64 trapped
        rt_fatal(70);
        return 0;
    }
    return wmul(h, BS_GOLD) >> (64 - hb);
}

@span(d, 32) fn bs_hd(d: u64) -> u64 {
    return bs_get64(d) & bs_hmask;
}

// (s + 1) & bs_hmask for a slot s <= bs_hmask.
fn bs_next(s: u64) -> u64 {
    let m = bs_hmask;
    return ((s & m) + 1) & m;
}

// Slot s of hash table t.
@span(t, n) fn bs_slot(t: u64, n: u64, s: u64) -> u64 {
    if s < n {
        return mem_ld64(t, n, s);
    }
    rt_fatal(70);
    return 0;
}

@span(t, n) fn bs_set_slot(t: u64, n: u64, s: u64, v: u64) -> u64 {
    if s < n {
        return mem_st64(t, n, s, v);
    }
    rt_fatal(70);
    return 0;
}

fn bs_eh(e: u64) -> u64 {
    let c = bs_cap;
    if e < c {
        return mem_ld64(bs_g_eht(c), c, e);
    }
    rt_fatal(70);
    return 0;
}

// Entry e's lengths word: certlen << 32 | blocklen.
fn bs_elw(e: u64) -> u64 {
    let c = bs_cap;
    if e < c {
        return mem_ld64(bs_g_elen(c), c, e);
    }
    rt_fatal(70);
    return 0;
}

fn bs_ecl(e: u64) -> u64 {
    return bs_elw(e) >> 32;
}

fn bs_ebl(e: u64) -> u64 {
    return bs_elw(e) & 4294967295;
}

// The address of entry e's digest.
@trusted("entry e's 32 bytes in bs_edig, the 32*bs_cap-byte mem_alloc8 span bs_open made when it set bs_cap (its only assignment); halts unless e < bs_cap") @span(return, 32) fn bs_ed(e: u64) -> u64 {
    let c = bs_cap;
    if e < c {
        let j = 32 * e;
        let n = 32 * c;
        if j <= n {
            return mem_at(bs_edig, n, j);
        }
    }
    rt_fatal(70);
    return bs_edig;
}

// The slot of height h in bs_th: the one holding its entry, else the empty
// slot that ends its probe run. The table is at most half full, so a run
// ends within bs_hs slots.
fn bs_hslot(h: u64) -> u64 {
    let s = bs_hh(h);
    let n = bs_hs;
    let t = bs_g_th(n);
    let k = 0;
    while k < BS_HSMAX fuel 1099511627776 {
        let v = bs_slot(t, n, s);
        if v == 0 {
            return s;
        }
        if bs_eh(v - 1) == h {
            return s;
        }
        s = bs_next(s);
        k = k + 1;
    }
    rt_fatal(70);
    return 0;
}

// The slot of digest d in bs_td, as bs_hslot.
@span(d, 32) fn bs_dslot(d: u64) -> u64 {
    let s = bs_hd(d);
    let n = bs_hs;
    let t = bs_g_td(n);
    let k = 0;
    while k < BS_HSMAX fuel 1099511627776 {
        let v = bs_slot(t, n, s);
        if v == 0 {
            return s;
        }
        if bs_eq32(bs_ed(v - 1), d) == 1 {
            return s;
        }
        s = bs_next(s);
        k = k + 1;
    }
    rt_fatal(70);
    return 0;
}

fn bs_by_height(h: u64) -> u64 {
    if bs_cap == 0 {
        return U64_ALL;
    }
    let n = bs_hs;
    let v = bs_slot(bs_g_th(n), n, bs_hslot(h));
    if v == 0 {
        return U64_ALL;
    }
    return v - 1;
}

@span(d, 32) fn bs_by_dig(d: u64) -> u64 {
    if bs_cap == 0 {
        return U64_ALL;
    }
    let n = bs_hs;
    let v = bs_slot(bs_g_td(n), n, bs_dslot(d));
    if v == 0 {
        return U64_ALL;
    }
    return v - 1;
}

// Point the height and digest slots of entry e at it (a later entry for the
// same key replaces the earlier one).
fn bs_link(e: u64) -> u64 {
    let c = bs_cap;
    if e < c {
        let n = bs_hs;
        bs_set_slot(bs_g_th(n), n, bs_hslot(bs_eh(e)), e + 1);
        bs_set_slot(bs_g_td(n), n, bs_dslot(bs_ed(e)), e + 1);
        return 0;
    }
    rt_fatal(70);
    return 0;
}

fn bs_clear_tables() -> u64 {
    let n = bs_hs;
    let th = bs_g_th(n);
    let td = bs_g_td(n);
    let i = 0;
    while i < n fuel 1099511627776 {
        mem_st64(th, n, i, 0);
        mem_st64(td, n, i, 0);
        i = i + 1;
    }
    return 0;
}

// Keep the newer half of the entries (append order) and rebuild the tables.
fn bs_prune() -> u64 {
    let c = bs_cap;
    let n = bs_n;
    let keep = c / 2;
    if keep > n {
        // bs_n - keep trapped
        rt_fatal(70);
        return 0;
    }
    let from = n - keep;
    let eht = bs_g_eht(c);
    let eoff = bs_g_eoff(c);
    let elen = bs_g_elen(c);
    let i = 0;
    while i < keep fuel 4294967296 {
        let j = from + i;
        if j < c && i < c {
            mem_st64(eht, c, i, mem_ld64(eht, c, j));
            mem_st64(eoff, c, i, mem_ld64(eoff, c, j));
            mem_st64(elen, c, i, mem_ld64(elen, c, j));
            bs_cpy(bs_ed(i), bs_ed(j), 32);
        } else {
            rt_fatal(70);
        }
        i = i + 1;
    }
    bs_n = keep;
    bs_clear_tables();
    i = 0;
    while i < keep fuel 4294967296 {
        bs_link(i);
        i = i + 1;
    }
    return 0;
}

// Index the record whose header is at hdr, stored at file offset off.
@span(hdr, BS_HDR) fn bs_index(hdr: u64, off: u64) -> u64 {
    if bs_n == bs_cap {
        bs_prune();
    }
    let c = bs_cap;
    let e = bs_n;
    if e < c {
        bs_n = e + 1;
        mem_st64(bs_g_eht(c), c, e, bs_get64(hdr + 16));
        mem_st64(bs_g_eoff(c), c, e, off);
        mem_st64(bs_g_elen(c), c, e, (bs_get32(hdr + 4) << 32) | bs_get32(hdr + 8));
        bs_cpy(bs_ed(e), hdr + 24, 32);
        bs_link(e);
        return e;
    }
    rt_fatal(70);
    return 0;
}

// --- file ------------------------------------------------------------------------

@trusted("pread(2) loop into the caller's buffer dst..dst+n") fn bs_pread(dst: u64, n: u64, off: u64) -> u64 {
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

@trusted("pwrite(2) loop from the caller's buffer src..src+n") fn bs_pwrite(src: u64, n: u64, off: u64) -> u64 {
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

// open(path, O_RDWR | O_CREAT, 0644)
@trusted("open(2) syscall") fn bs_sys_open(path: u64) -> u64 {
    return syscall6(SYS_OPEN, path, 66, 420, 0, 0, 0);
}

// lseek(fd, 0, SEEK_END)
@trusted("lseek(2) syscall") fn bs_sys_end(fd: u64) -> u64 {
    return syscall6(8, fd, 0, 2, 0, 0, 0);
}

@trusted("ftruncate(2) syscall") fn bs_sys_trunc(fd: u64, off: u64) -> u64 {
    return syscall6(77, fd, off, 0, 0, 0, 0);
}

// A plausible header at hdr for a record at off in a file of size bytes:
// the record's total length, else 0.
@span(hdr, BS_HDR) fn bs_hdr_ok(hdr: u64, off: u64, size: u64) -> u64 {
    if bs_get32(hdr) != BS_MAGIC || bs_get32(hdr + 12) != 0 {
        return 0;
    }
    let cl = bs_get32(hdr + 4);
    let bl = bs_get32(hdr + 8);
    if cl > BS_CMAX || bl == 0 || bl > BS_BMAX {
        return 0;
    }
    let len = BS_HDR + cl + bl;
    // off + len > size
    if off > size {
        return 0;
    }
    if len > size - off {
        return 0;
    }
    return len;
}

// The total length of the record whose header is at hdr: one bs_open's first
// pass found whole (a length past the limits halts).
@span(hdr, BS_HDR) fn bs_rlen(hdr: u64) -> u64 {
    let cl = bs_get32(hdr + 4);
    let bl = bs_get32(hdr + 8);
    if cl <= BS_CMAX && bl <= BS_BMAX {
        return BS_HDR + cl + bl;
    }
    rt_fatal(70);
    return BS_HDR;
}

fn bs_open(path: u64, cap: u64) -> u64 {
    if cap > BS_CAPMAX {
        // the tables could not be allocated
        rt_fatal(70);
        return 0;
    }
    let hb = 1;
    while hb < 40 && (1 << hb) < 2 * cap fuel 40 {
        hb = hb + 1;
    }
    if hb > 40 {
        rt_fatal(70);
        return 0;
    }
    let hs = 1 << hb;
    if hs > BS_HSMAX || hs == 0 {
        rt_fatal(70);
        return 0;
    }
    bs_hbits = hb;
    bs_hs = hs;
    bs_hmask = hs - 1;
    bs_cap = cap;
    bs_n = 0;
    bs_trunc = 0;
    bs_puts = 0;
    bs_eht = mem_alloc64(cap);
    bs_eoff = mem_alloc64(cap);
    bs_elen = mem_alloc64(cap);
    bs_edig = mem_alloc8(32 * cap);
    bs_th = mem_alloc64(hs);
    bs_td = mem_alloc64(hs);
    bs_hdr = mem_alloc8(BS_HDR);
    bs_wbuf = mem_alloc8(BS_RMAX);
    bs_clear_tables();
    let hd = bs_g_hdr();
    let wb = bs_g_wbuf();
    let fd = bs_sys_open(path);
    if sk_bad(fd) {
        bs_cap = 0;
        return 0;
    }
    bs_fd = fd;
    let size = bs_sys_end(fd);
    if sk_bad(size) {
        size = 0;
    }
    if size > BS_FMAX {
        rt_fatal(70);
        return 0;
    }
    // pass 1: the end of the last whole record, and where that record starts
    let off = 0;
    let last = U64_ALL;
    let k = 0;
    let more = 1;
    while more == 1 && k < BS_SCAN fuel 4294967296 {
        more = 0;
        if off <= size && BS_HDR <= size - off {
            if bs_pread(hd, BS_HDR, off) == 1 {
                let len = bs_hdr_ok(hd, off, size);
                if len != 0 && len <= BS_RMAX && off <= BS_FMAX {
                    last = off;
                    off = off + len;
                    more = 1;
                }
            }
        }
        k = k + 1;
    }
    if more == 1 && off <= size && BS_HDR <= size - off {
        // the scan's fuel ran out
        rt_fatal(70);
        return 0;
    }
    // the last record's checksum (a crash can leave its body unwritten)
    if last != U64_ALL {
        bs_pread(hd, BS_HDR, last);
        let len = bs_rlen(hd);
        if len >= BS_HDR && len <= BS_RMAX {
            if bs_pread(wb, len, last) == 0 || bs_sum(wb, len - BS_HDR) != bs_get64(wb + 56) {
                off = last;
            }
        }
    }
    if off < size {
        bs_trunc = size - off;
        bs_sys_trunc(fd, off);
    }
    bs_size = off;
    // pass 2: index
    let p = 0;
    k = 0;
    while k < BS_SCAN fuel 4294967296 {
        if p >= off || p > BS_FMAX {
            return 1;
        }
        bs_pread(hd, BS_HDR, p);
        bs_index(hd, p);
        let len = bs_rlen(hd);
        if len > BS_RMAX {
            rt_fatal(70);
            return 0;
        }
        p = p + len;
        k = k + 1;
    }
    if p < off {
        // the scan's fuel ran out
        rt_fatal(70);
    }
    return 1;
}

@span(d, 32, c, cl, b, bl) fn bs_put(h: u64, d: u64, c: u64, cl: u64, b: u64, bl: u64) -> u64 {
    if bs_cap == 0 || cl > BS_CMAX || bl == 0 || bl > BS_BMAX {
        return 0;
    }
    let e = bs_by_height(h);
    if e != U64_ALL && bs_eq32(bs_ed(e), d) == 1 && (cl == 0 || bs_ecl(e) != 0) {
        return 0;
    }
    let r = bs_g_wbuf();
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
    let sz = bs_size;
    if sz > BS_FMAX {
        rt_fatal(70);
        return 0;
    }
    if bs_pwrite(r, len, sz) == 0 {
        // a partial record is cut off at the next open
        return 0;
    }
    bs_index(r, sz);
    bs_size = sz + len;
    let np = bs_puts;
    if np == U64_ALL {
        rt_fatal(70);
        return 0;
    }
    bs_puts = np + 1;
    return 1;
}

// bs_read's dst: the caller's buffer for entry e's whole record (BS_HDR +
// certlen + blocklen bytes), which bs_pread fills; its header and checksum.
@trusted("bs_read's contract: dst maps the entry's record of len = BS_HDR + cl + bl bytes, which bs_pread just filled; halts unless BS_HDR <= len") @span(return, BS_HDR) fn bs_rhdr(dst: u64, len: u64) -> u64 {
    if len < BS_HDR {
        rt_fatal(70);
        return 0;
    }
    return dst;
}

@trusted("bs_read's contract: dst maps the entry's record of BS_HDR + body bytes; halts unless body <= BS_BODYMAX") fn bs_rsum(dst: u64, body: u64) -> u64 {
    if body > BS_BODYMAX {
        rt_fatal(70);
        return 0;
    }
    return bs_fnv(bs_fnv(BS_FNV0, dst, 56), dst + BS_HDR, body);
}

fn bs_read(e: u64, dst: u64) -> u64 {
    let w = bs_elw(e);
    let cl = w >> 32;
    let bl = w & 4294967295;
    let len = BS_HDR + cl + bl;
    let c = bs_cap;
    if e >= c {
        return 0;
    }
    if bs_pread(dst, len, mem_ld64(bs_g_eoff(c), c, e)) == 0 {
        return 0;
    }
    let hd = bs_rhdr(dst, len);
    bs_cl = bs_get32(hd + 4);
    bs_bl = bs_get32(hd + 8);
    if bs_get32(hd) != BS_MAGIC || bs_cl != cl || bs_bl != bl {
        return 0;
    }
    if cl > BS_CMAX || bl > BS_BMAX {
        // indexed records were checked against the limits
        rt_fatal(70);
        return 0;
    }
    if bs_rsum(dst, cl + bl) != bs_get64(hd + 56) {
        return 0;
    }
    return 1;
}

// bs_read into dst, a span of dn bytes: halts when entry e's record
// (BS_HDR + its certificate and block lengths) does not fit.
@span(dst, dn) fn bs_read_s(e: u64, dst: u64, dn: u64) -> u64 {
    if e < bs_cap {
        let w = bs_elw(e);
        if BS_HDR + (w >> 32) + (w & 4294967295) > dn {
            rt_fatal(70);
            return 0;
        }
    }
    return bs_read(e, dst);
}

@trusted("fdatasync(2) syscall") fn bs_sync() -> u64 {
    if bs_fd != 0 {
        syscall6(75, bs_fd, 0, 0, 0, 0, 0);
    }
    return 0;
}
