// xe_ring.tl: xe's single-producer single-consumer rings in shared memory,
// prefix xq_ (docs/engine/xe_intake.md section 5). A ring holds cap
// fixed-size records (rsz bytes: 256 for an XR record, 4 for a u32 ref);
// a ring of 1-byte records is a raw-bytes arena (xb_*: variable-length
// byte records at a monotonic byte offset, XR.raw_ref). Rings are made
// before the fork (xq_new over xe_mem.tl's region), then one process
// claims each side (xq_claim, xq_claim_cons).
//
// Control block (XQ_CB bytes, one 64-byte line per writer):
//   0    head: records published (monotonic), the producer's | 8 wakes
//   64   tail: records released (monotonic), the consumer's | 8 sleeps
//   128  bell: 1 while a consumer sleeps on this ring's bell (xq_bell:
//        a consumer of several rings sleeps on one); a producer that
//        sees 1 stores 0 and wakes it (the one word with two writers:
//        the consumer arms it, anyone disarms it)
//   192  1 while the producer sleeps for room (xq_room_wait)
// Positions are monotonic u64s; record pos lives at (pos & (cap - 1)).
// The producer writes records at [head, head + n) and publishes them with
// one store of head (xq_publish, any batch size); the consumer reads
// [tail, head) and frees them with one store of tail (xq_release). Under
// x86 TSO stores are seen in order, so a published record's bytes are
// visible before its head. Nothing on the busy path makes a system call:
// a producer wakes the consumer only when the bell says it sleeps. A store
// then a load of another word may still be reordered (TSO's store buffer),
// so a wake can be missed; the sleeper's futex wait is therefore bounded
// (ns), which bounds the delay such a miss adds.
//
// One producer and one consumer per ring, each a process: the claim is a
// word of a private page that fork(2) gives the child zero-filled
// (r3s_wof, MADV_WIPEONFORK), so a forked copy of the producer (or the
// consumer) holds no claim, and xq_prod / xq_cons, which every write
// takes, halt it (exit XQ_HALT + 13 = 102) before it writes a record or a
// cursor. The tokens are XqProd and XqCons, stale past a fork (tl0c 118).
//
// Answers: a ring made with ans = 1 is not reused past what its producer
// acknowledged (xq_ack): the consumer writes a verdict into each record
// before it releases it, and the producer reads the verdicts of
// [its acknowledged position, xq_released(id)) before it acknowledges them.
//
// Budget (bench box target): xq_publish + xq_avail + xq_release at most
// 0.05 us per record amortized over batches of 64-256.

const XQ_HALT = 89;
const XQ_E_CLAIM = 13;
const XQ_MAX = 64;
const XQ_CB = 256;
const XQ_RSMAX = 65536;
const XQ_CAPMAX = 4294967296;
const XQ_NONE = 18446744073709551615;

unit XqProd = xq_prod until fork;
unit XqCons = xq_cons until fork;

@capacity(64, drop) var xq_n: u64;   // rings made
var xq_cb: [u64; 64];         // control blocks (xe_mem.tl's region)
var xq_rb: [u64; 64];         // record areas
var xq_mk: [u64; 64];         // cap - 1
var xq_rs: [u64; 64];         // record size
var xq_an: [u64; 64];         // 1: answered (xq_ack bounds the producer)
var xq_bl: [u64; 64];         // the ring whose bell the consumer sleeps on
// the producer's view (its process)
var xq_ph: [u64; 64];         // next position to write
var xq_pl: [u64; 64];         // positions below this are free to write
var xq_pk: [u64; 64];         // acknowledged (answered rings)
var xq_nw: [u64; 64];         // wakes sent
// the consumer's view (its process)
var xq_ct: [u64; 64];         // next position to read
var xq_ch: [u64; 64];         // head as last read
var xq_ns: [u64; 64];         // sleeps
var xq_wp0: u64;              // the claims' private page (r3s_wof)
var xq_m_claim: [u8; 48] = "\nxe_ring: a write outside the ring's owner: ";

// Ring id's control block.
@trusted("xq_cb[id] is the XQ_CB-byte block xq_new got from xm_alloc for ring id (its only assignment), shared memory mapped before every fork; id < xq_n checked (halts otherwise)") @span(return, XQ_CB) fn xq_c(id: u64) -> u64 {
    if id >= xq_n || id >= XQ_MAX {
        exit(XQ_HALT);
    }
    return xq_cb[id];
}

// Bytes [off, off + n) of ring id's record area.
@trusted("xq_rb[id] is the (xq_mk[id] + 1) * xq_rs[id]-byte area xq_new got from xm_alloc for ring id (its only assignment; id < xq_n checked); off + n within it is checked (halts otherwise)") @span(return, n) fn xq_bytes(id: u64, off: u64, n: u64) -> u64 {
    if id >= xq_n || id >= XQ_MAX {
        exit(XQ_HALT);
    }
    let sz = (xq_mk[id] + 1) * xq_rs[id];
    if off > sz || n > sz - off {
        exit(XQ_HALT);
    }
    return xq_rb[id] + off;
}

@total fn xq_id(id: u64) -> u64 {
    if id >= xq_n || id >= XQ_MAX {
        exit(XQ_HALT);
        return 0;
    }
    return id;
}

// A ring of cap records of rsz bytes (cap a power of two, at most 2^32;
// rsz at most 65536), answered when ans is 1: its id, or XQ_NONE when the
// arguments are out of range or XQ_MAX rings exist. Before any fork.
fn xq_new(cap: u64, rsz: u64, ans: u64) -> u64 {
    if xq_n == XQ_MAX || cap == 0 || cap > XQ_CAPMAX || (cap & (cap - 1)) != 0 || rsz == 0 || rsz > XQ_RSMAX {
        return XQ_NONE;
    }
    let c = xm_alloc(XQ_CB);
    let r = xm_alloc(cap * rsz);
    let id = xq_n;
    xq_cb[id] = c;
    xq_rb[id] = r;
    xq_mk[id] = cap - 1;
    xq_rs[id] = rsz;
    xq_an[id] = ans & 1;
    xq_bl[id] = id;
    xq_ph[id] = 0;
    xq_pl[id] = cap;
    xq_pk[id] = 0;
    xq_ct[id] = 0;
    xq_ch[id] = 0;
    xq_n = xq_n + 1;
    return id;
}

// Ring id's consumer sleeps on ring bid's bell (both consumed by the same
// process): one futex for every ring a consumer reads. Before any fork.
@total fn xq_bell(id: u64, bid: u64) -> u64 {
    let i = xq_id(id);
    xq_bl[i] = xq_id(bid);
    return 0;
}

@total fn xq_cap(id: u64) -> u64 {
    return xq_mk[xq_id(id)] + 1;
}

@total fn xq_rsz(id: u64) -> u64 {
    return xq_rs[xq_id(id)];
}

// ---- claims and tokens ----

@trusted("xq_wp0 is 0 or the 4096-byte private page r3s_wof made in xq_wp_set (its only assignment); halts on 0") @span(return, 4096) fn xq_wp() -> u64 {
    if xq_wp0 == 0 {
        exit(XQ_HALT);
    }
    return xq_wp0;
}

@total fn xq_wp_set(w: u64, v: u64) -> u64 {
    if xq_wp0 == 0 {
        xq_wp0 = r3s_wof();
    }
    let p = xq_wp();
    store64(p + 8 * (w & 127), v);
    return 0;
}

@total fn xq_wp_get(w: u64) -> u64 {
    if xq_wp0 == 0 {
        return 0;
    }
    let p = xq_wp();
    return load64(p + 8 * (w & 127));
}

@total fn xq_claim_fail(id: u64, side: u64) -> u64 {
    flush();
    let i = 0;
    while i < 48 fuel 48 {
        let c = xq_m_claim[i];
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    put('r'); put('i'); put('n'); put('g'); put(' ');
    put_num(id);
    put(' '); put('s'); put('i'); put('d'); put('e'); put(' ');
    put_num(side);
    put(' '); put('p'); put('i'); put('d'); put(' ');
    put_num(r3s_getpid());
    put(10);
    flush();
    exit(XQ_HALT + XQ_E_CLAIM);
    return 0;
}

// The calling process becomes ring id's producer (after the fork that
// made it): its cursors are read from the ring.
@total fn xq_claim(id: u64) -> u64 {
    let i = xq_id(id);
    let c = xq_c(i);
    let h = load64(c);
    xq_ph[i] = h;
    let t = load64(c + 64);
    xq_pk[i] = t;
    xq_pl[i] = wadd(t, xq_mk[i] + 1);
    xq_wp_set(i, 1);
    return 0;
}

// The calling process becomes ring id's consumer.
@total fn xq_claim_cons(id: u64) -> u64 {
    let i = xq_id(id);
    let c = xq_c(i);
    let t = load64(c + 64);
    xq_ct[i] = t;
    xq_ch[i] = load64(c);
    xq_wp_set(64 + i, 1);
    return 0;
}

// The producer's token for ring id: halts (exit 102) outside the process
// that claimed it, a forked copy of that one included.
@total fn xq_prod(id: u64) -> XqProd {
    let i = xq_id(id);
    if xq_wp_get(i) != 1 {
        return xq_claim_fail(i, 0);
    }
    return 1;
}

@total fn xq_cons(id: u64) -> XqCons {
    let i = xq_id(id);
    if xq_wp_get(64 + i) != 1 {
        return xq_claim_fail(i, 1);
    }
    return 1;
}

// ---- records ----

// Record pos of ring id (rsz must be the ring's record size).
@span(return, rsz) fn xq_at(id: u64, pos: u64, rsz: u64) -> u64 {
    let i = xq_id(id);
    if rsz != xq_rs[i] {
        exit(XQ_HALT);
    }
    return xq_bytes(i, wmul(pos & xq_mk[i], rsz), rsz);
}

// ---- the producer ----

// Room for up to want records at [xq_head(id), + n): n (0: full).
@total fn xq_reserve(p: XqProd, id: u64, want: u64) -> u64 {
    let i = xq_id(id);
    let h = xq_ph[i];
    let lim = xq_pl[i];
    if lim <= h || lim - h < want {
        if xq_an[i] == 1 {
            lim = wadd(xq_pk[i], xq_mk[i] + 1);
        } else {
            lim = wadd(load64(xq_c(i) + 64), xq_mk[i] + 1);
        }
        xq_pl[i] = lim;
    }
    if lim <= h {
        return 0;
    }
    let n = lim - h;
    if n > want {
        n = want;
    }
    return n;
}

// The next position the producer writes.
@total fn xq_head(id: u64) -> u64 {
    return xq_ph[xq_id(id)];
}

// Publishes the n records written at [xq_head(id), + n) (n at most what
// xq_reserve gave): one store of head; a wake only when the consumer
// sleeps on the ring's bell.
@total fn xq_publish(p: XqProd, id: u64, n: u64) -> u64 {
    let i = xq_id(id);
    let h = wadd(xq_ph[i], n);
    if h > xq_pl[i] {
        exit(XQ_HALT);
    }
    xq_ph[i] = h;
    let c = xq_c(i);
    store64(c, h);
    let b = xq_c(xq_bl[i]);
    if load64(b + 128) != 0 {
        store64(b + 128, 0);
        r3s_wake(b + 128);
        xq_nw[i] = wadd(xq_nw[i], 1);
    }
    return 0;
}

// The consumer's released position (records below it carry their
// verdicts, on an answered ring).
@total fn xq_released(id: u64) -> u64 {
    return load64(xq_c(xq_id(id)) + 64);
}

// An answered ring's producer read the verdicts below upto (at most
// xq_released): their slots may be written again.
@total fn xq_ack(p: XqProd, id: u64, upto: u64) -> u64 {
    let i = xq_id(id);
    if upto < xq_pk[i] || upto > load64(xq_c(i) + 64) {
        exit(XQ_HALT);
    }
    xq_pk[i] = upto;
    return 0;
}

@total fn xq_acked(id: u64) -> u64 {
    return xq_pk[xq_id(id)];
}

// The producer waits (at most ns) for room: sleeps on the tail word until
// the consumer releases. Returns xq_reserve(p, id, want) after.
@total fn xq_room_wait(p: XqProd, id: u64, want: u64, ns: u64) -> u64 {
    let n = xq_reserve(p, id, want);
    if n != 0 || xq_an[xq_id(id)] == 1 {
        return n;
    }
    let c = xq_c(xq_id(id));
    store64(c + 192, 1);
    let t = load64(c + 64);
    n = xq_reserve(p, id, want);
    if n == 0 {
        r3s_wait(c + 64, t, ns);
    }
    store64(c + 192, 0);
    return xq_reserve(p, id, want);
}

@total fn xq_wakes(id: u64) -> u64 {
    return xq_nw[xq_id(id)];
}

// ---- the consumer ----

// Up to max records ready at [xq_pos(id), + n): n.
@total fn xq_avail(c: XqCons, id: u64, max: u64) -> u64 {
    let i = xq_id(id);
    let t = xq_ct[i];
    let h = xq_ch[i];
    if h <= t || h - t < max {
        h = load64(xq_c(i));
        xq_ch[i] = h;
    }
    if h <= t {
        return 0;
    }
    let n = h - t;
    if n > max {
        n = max;
    }
    return n;
}

// The next position the consumer reads.
@total fn xq_pos(id: u64) -> u64 {
    return xq_ct[xq_id(id)];
}

// Releases the n records at [xq_pos(id), + n): one store of tail; a wake
// when the producer sleeps for room.
@total fn xq_release(c: XqCons, id: u64, n: u64) -> u64 {
    let i = xq_id(id);
    let t = wadd(xq_ct[i], n);
    if t > xq_ch[i] {
        exit(XQ_HALT);
    }
    xq_ct[i] = t;
    let b = xq_c(i);
    store64(b + 64, t);
    if load64(b + 192) != 0 {
        r3s_wake(b + 64);
    }
    return 0;
}

// The bell: a consumer arms it (ring bid's: the bell its rings share),
// looks at its rings once more, and sleeps only when they are all empty
// (xq_sleep); a producer's publish disarms it and wakes the sleeper.
@total fn xq_arm(c: XqCons, bid: u64) -> u64 {
    store64(xq_c(xq_id(bid)) + 128, 1);
    return 0;
}

// Sleeps at most ns while ring bid's bell stays armed; disarms it after.
@total fn xq_sleep(c: XqCons, bid: u64, ns: u64) -> u64 {
    let i = xq_id(bid);
    let b = xq_c(i);
    r3s_wait(b + 128, 1, ns);
    store64(b + 128, 0);
    xq_ns[i] = wadd(xq_ns[i], 1);
    return 0;
}

@total fn xq_disarm(c: XqCons, bid: u64) -> u64 {
    store64(xq_c(xq_id(bid)) + 128, 0);
    return 0;
}

// One ring, its own bell: records ready (up to max), after sleeping at
// most ns when there were none.
@total fn xq_wait(c: XqCons, id: u64, max: u64, ns: u64) -> u64 {
    let n = xq_avail(c, id, max);
    if n != 0 {
        return n;
    }
    let b = xq_bl[xq_id(id)];
    xq_arm(c, b);
    n = xq_avail(c, id, max);
    if n == 0 {
        xq_sleep(c, b, ns);
        return xq_avail(c, id, max);
    }
    xq_disarm(c, b);
    return n;
}

@total fn xq_sleeps(id: u64) -> u64 {
    return xq_ns[xq_id(id)];
}

// ---- raw-bytes arenas: rings of 1-byte records ----

// An arena of cap bytes (a power of two): its ring id.
fn xb_new(cap: u64) -> u64 {
    return xq_new(cap, 1, 0);
}

// len contiguous bytes for the producer: their monotonic offset (XR
// raw_ref; the bytes at xb_at(id, off, len)), or XQ_NONE when the arena
// lacks room (or len is over its size). The bytes are published with the
// records that name them: write them before that ring's xq_publish.
@total fn xb_reserve(p: XqProd, id: u64, len: u64) -> u64 {
    let i = xq_id(id);
    let cap = xq_mk[i] + 1;
    if len > cap {
        return XQ_NONE;
    }
    let h = xq_ph[i];
    let ph = h & xq_mk[i];
    if ph > cap - len {
        h = wadd(h, wsub(cap, ph));     // no room before the end: wrap
    }
    let end = wadd(h, len);
    if end > xq_pl[i] {
        xq_pl[i] = wadd(load64(xq_c(i) + 64), cap);
        if end > xq_pl[i] {
            return XQ_NONE;
        }
    }
    xq_ph[i] = end;
    return h;
}

// The len bytes at monotonic offset off (one xb_reserve gave).
@span(return, len) fn xb_at(id: u64, off: u64, len: u64) -> u64 {
    let i = xq_id(id);
    return xq_bytes(i, off & xq_mk[i], len);
}

// The consumer is done with every byte below offset upto.
@total fn xb_release(c: XqCons, id: u64, upto: u64) -> u64 {
    let i = xq_id(id);
    if upto < xq_ct[i] {
        return 0;
    }
    xq_ct[i] = upto;
    store64(xq_c(i) + 64, upto);
    return 0;
}
