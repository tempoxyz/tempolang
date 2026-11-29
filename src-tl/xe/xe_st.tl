// xe_st.tl: xe's state interface, the layouts and calls shared by xe's hot
// tier (the arenas), its cold tier (disk3, or xe_cold_mem.tl over the
// node's in-memory store), the root engine (r3) and persistence
// (docs/engine/xe_state_iface.md). Prefixes: xs_ (layouts, the shared
// region, the owner), xk_ (the key table), xw_ (the write set and the
// shards' slices).
//
// The key table. Every key xe holds (a storage slot, or an account) has a
// key id (kid, 1..cap-1; 0 is none) and one 128-byte entry, in shared
// memory mapped before any fork, written once when the key is interned:
//   hashed owner keccak(addr) 32 @0 | hashed slot keccak(slot) 32 @32 |
//   raw slot 32 @64 | raw addr 20 @96 | kind u8 @116 | freed block u64 @120
// so neither r3, the stager nor exec hashes a key again: a write set names
// keys by kid and every reader resolves kid -> keys here. Only the owner
// (xs_own: the process that called xs_open, xe's leader L) interns, frees
// and reclaims; any forked process reads entries by kid. A kid freed in
// block f (the key left xe's hot tier) stays valid, with the same keys, until
// block f is committed: the owner reuses it only once f <= the committed
// watermark (xk_reusable), which the owner publishes as
// min(stager done, r3 closed). An intern of a freed key not yet reclaimed
// revives the same kid. A kid's low nibble is the first nibble of its r3
// trie key (kid classes, xk_intern), so r3's workers split a write set by
// kid alone.
//
// The write set. One 40-byte entry per written key per block:
//   kid | kind << 32 (one word) @0 | value 32 (big-endian word) @8
// in a ring of cap entries (xw_*), with a parallel ring of 32-byte old
// values (the key's committed value before the block: the undo log a fork
// switch replays backwards). Each key has exactly one emitter per block (its
// owner shard; fee accumulators and the cold tier on L), which emits only
// the key's final value, so no reader orders or dedups entries. Shards
// publish their entries on their own xq ring (xe_ring.tl, session XqBatch);
// the owner copies each ring's entries into the block's range (xw_take). A block's
// range is [off, off + n) of the ring's monotonic index (xw_end), and stays
// until the owner releases it (xw_release) once the block is committed or
// dropped.
//
// Kinds: XS_K_SLOT (a storage slot) is the hot shape's only kind. The
// general tier also emits an account (one kid, interned as XS_K_ABAL with
// slot zero) as three consecutive entries ABAL, ANONCE (the value's low 8
// bytes), ACH (zero: the account is absent), then ACC whenever its TIP-1108
// commitment is nonzero or changed (r3 builds the account leaf from the
// group, so a group without ACC writes cc as zero), and
// XS_K_DEL (the account and its storage removed) ahead of every other
// entry of that owner in the block: the owner's own entries go first in a
// block's range.

const XS_HALT = 93;

const XS_KE = 128;
const XS_K_HOWN = 0;
const XS_K_HSLOT = 32;
const XS_K_SLOTB = 64;
const XS_K_ADDR = 96;
const XS_K_KIND = 116;     // u8
const XS_K_FREED = 120;

const XS_WE = 40;
const XS_W_KK = 0;        // kid (low 32 bits) | kind << 32
const XS_W_VAL = 8;

const XS_SE = 72;         // a shard entry: an XS_WE entry, then the old value 32 @40
const XS_S_OLD = 40;

const XS_K_SLOT = 0;
const XS_K_ABAL = 1;
const XS_K_ANONCE = 2;
const XS_K_ACH = 3;
const XS_K_ACC = 4;
const XS_K_DEL = 5;
const XS_K_MAX = 5;

// The control page, shared: committed watermark @0 (owner) | ring head @64
// (owner) | ring tail @128 (owner) | interned @192 | reclaimed @256 |
// revived @320.
const XS_CTLB = 4096;
const XS_C_DONE = 0;
const XS_C_HEAD = 64;
const XS_C_TAIL = 128;
const XS_C_NK = 192;
const XS_C_NR = 256;
const XS_C_NV = 320;
const XS_CAPMAX = 268435456;
const XS_PMAX = 32;       // index probe length (xk_cell)  // key table / ring / slice entries, at most 2^28

var xs_kt: u64;           // key table, XS_KE * xs_kcap bytes (shared)
@range(268435456) var xs_kcap: u64;
var xs_ix: u64;           // index: 8-byte cells, tag 32 | kid 32 (shared, owner-written)
@range(536870912) var xs_icap: u64;         // cells: 2 * xs_kcap
var xs_fq: u64;           // freed queue: 16-byte (kid, block) entries, FIFO (private to the owner)
var xs_fh: u64;           // queue head (next push), monotonic
var xs_ft: u64;           // queue tail (next pop), monotonic
var xs_fs: u64;           // free kids: 16 stacks (one a class) of xs_kcap / 16 8-byte entries (private)
var xs_fsc: [u64; 16];    // each class's free kids
var xs_flast: u64;        // the last free's block (frees come in block order)
var xs_nx: [u64; 16];     // each class's next never-used kid
var xs_hh: [u8; 32];      // the key being interned: hashed owner
var xs_hs: [u8; 32];      //   and hashed slot
var xs_ws: u64;           // write-set ring, XS_WE * xs_wcap (shared)
var xs_wo: u64;           // old values, 32 * xs_wcap (shared)
@range(268435456) var xs_wcap: u64;
var xs_ctl: u64;          // control page and slices (shared)
var xs_ctlb: u64;
var xs_wp0: u64;          // the owner's handle page (MADV_WIPEONFORK)
var xs_boff: u64;
var xs_orole: u64;         // the role xs_adopt accepts (0: the opener owns the regions)         // the open block's first ring index
var xs_m_own: [u8; 40] = "\nxe_st: owner call outside the owner: ";

// ---- memory ----

// The shared regions are xe_mem's (src-tl/xe/xe_mem.tl): xs_plan plans
// them, xm_open maps and prefaults them before any fork, xs_open takes
// them. A process forked later attaches (xm_attach) before its hot loop.

// n private bytes (the owner's own queues), faulted in now.
@trusted("mmap(2) MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE of n bytes; halts when it fails, so the result maps n zeroed bytes") @span(return, n) fn xs_pmap(n: u64) -> u64 {
    let p = syscall6(9, 0, n, 3, 0x8022, wsub(0, 1), 0);
    if p > 18446744073709547520 {
        exit(XS_HALT);
    }
    return p;
}

@trusted("mmap(2) of one private page, then madvise(2) MADV_WIPEONFORK: every later fork's child sees it zero-filled; halts when either fails") @span(return, 4096) fn xs_wof() -> u64 {
    let p = syscall6(9, 0, 4096, 3, 34, wsub(0, 1), 0);
    if p > 18446744073709547520 {
        exit(XS_HALT);
    }
    if syscall6(28, p, 4096, 18, 0, 0, 0) != 0 {
        exit(XS_HALT);
    }
    return p;
}

@trusted("raw syscall: getpid") fn xs_getpid() -> u64 {
    return syscall6(39, 0, 0, 0, 0, 0, 0);
}

// d[0..32) = s[0..32)
@total @span(d, 32, s, 32) fn xs_cp32(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    return 0;
}

@total @span(d, 20, s, 20) fn xs_cp20(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store8(d + 16, load8(s + 16));
    store8(d + 17, load8(s + 17));
    store8(d + 18, load8(s + 18));
    store8(d + 19, load8(s + 19));
    return 0;
}

@total @span(d, 32) fn xs_zero32(d: u64) -> u64 {
    store64(d, 0);
    store64(d + 8, 0);
    store64(d + 16, 0);
    store64(d + 24, 0);
    return 0;
}

// ---- the regions (each base was set once by xs_open) ----
//
// Each accessor gives one entry of a region whose base and capacity
// xs_open set once (their only assignment): the index is masked by, or
// checked against, the capacity, so the entry lies inside the mapping.

@trusted("xs_kt is 0 or the XS_KE * xs_kcap-byte shared region xs_open took from xe_mem's plan (xm_at); kid is checked below xs_kcap (a halt otherwise), so the entry lies inside it; halts on 0") @span(return, XS_KE) fn xk_ent(kid: u64) -> u64 {
    if xs_kt == 0 || kid == 0 || kid >= xs_kcap {
        exit(XS_HALT);
    }
    return xs_kt + kid * XS_KE;
}

@trusted("xs_ix is 0 or the 8 * xs_icap-byte shared region xs_open took from xe_mem's plan (xm_at) (xs_icap a power of two); c is masked by xs_icap - 1; halts on 0") @span(return, 8) fn xs_icell(c: u64) -> u64 {
    if xs_ix == 0 {
        exit(XS_HALT);
    }
    return xs_ix + 8 * (c & (xs_icap - 1));
}

@trusted("xs_fq is 0 or the 16 * xs_kcap-byte private mapping xs_open made (xs_kcap a power of two); i is masked by xs_kcap - 1; halts on 0") @span(return, 16) fn xs_fqe(i: u64) -> u64 {
    if xs_fq == 0 {
        exit(XS_HALT);
    }
    return xs_fq + 16 * (i & (xs_kcap - 1));
}

@trusted("xs_fs is 0 or the 8 * xs_kcap-byte private mapping xs_open made (xs_kcap a power of two); i is masked by xs_kcap - 1; halts on 0") @span(return, 8) fn xs_fse(i: u64) -> u64 {
    if xs_fs == 0 {
        exit(XS_HALT);
    }
    return xs_fs + 8 * (i & (xs_kcap - 1));
}

// Ring entry i (a monotonic index, masked), and its old value.
@trusted("xs_ws is 0 or the XS_WE * xs_wcap-byte shared region xs_open took from xe_mem's plan (xm_at) (xs_wcap a power of two); i is masked by xs_wcap - 1; halts on 0") @span(return, XS_WE) fn xw_ent(i: u64) -> u64 {
    if xs_ws == 0 {
        exit(XS_HALT);
    }
    return xs_ws + XS_WE * (i & (xs_wcap - 1));
}

@trusted("xs_wo is 0 or the 32 * xs_wcap-byte shared region xs_open took from xe_mem's plan (xm_at) (xs_wcap a power of two); i is masked by xs_wcap - 1; halts on 0") @span(return, 32) fn xw_oldp(i: u64) -> u64 {
    if xs_wo == 0 {
        exit(XS_HALT);
    }
    return xs_wo + 32 * (i & (xs_wcap - 1));
}

@trusted("xs_ctl is 0 or the xs_ctlb-byte shared region xs_open took from xe_mem's plan (xm_at), xs_ctlb >= XS_CTLB; halts on 0") @span(return, XS_CTLB) fn xs_ctlp() -> u64 {
    if xs_ctl == 0 {
        exit(XS_HALT);
    }
    return xs_ctl;
}

@trusted("xs_wp0 is 0 or the 4096-byte private page xs_wof made in xs_open (its only assignment); halts on 0") @span(return, 4096) fn xs_wp() -> u64 {
    if xs_wp0 == 0 {
        exit(XS_HALT);
    }
    return xs_wp0;
}

// ---- the owner ----
//
// Only the process that called xs_open interns, frees, reclaims, opens a
// block's range, copies the slices into it and moves the watermark. Its
// handle is word 0 of a private MADV_WIPEONFORK page, so a forked shard,
// root worker or stager holds none; an owner call there halts in xs_own
// (exit XS_HALT) naming the caller's site. The token goes stale at a fork
// (tl0c 118).
unit XsOwn = xs_own until fork;

@total fn xs_isown() -> u64 {
    if xs_wp0 == 0 {
        return 0;
    }
    if load64(xs_wp()) != 1 {
        return 0;
    }
    return 1;
}

// An owner call outside the owner: the message, then exit XS_HALT. Never
// returns, so its path costs nothing in xs_own's bound (tl0c ic_halt).
fn xs_own_die(site: u64) -> u64 {
    flush();
    let i = 0;
    while i < 40 fuel 40 {
        let c = xs_m_own[i];
        if c == 0 {
            break;
        }
        put(c);
        i = i + 1;
    }
    put_num(xs_getpid());
    put(' '); put('s'); put('i'); put('t'); put('e'); put(' ');
    put_num(site);
    put(10);
    flush();
    exit(XS_HALT);
    return 0;
}

@insns(31)
@total fn xs_own(site: u64) -> XsOwn {
    if xs_isown() == 0 {
        xs_own_die(site);
        return 0;
    }
    return 1;
}

// Plan the shared regions in xe_mem's plan (src-tl/xe/xe_mem.tl), before
// xm_open, for kcap keys (a power of two), wcap write-set entries (a power
// of two): the key table XM_R_KT, its index XM_R_KIX, the write-set ring
// XM_R_WR and its old values XM_R_WO, the control page XM_R_CTL (the
// shards' rings are xe_ring.tl's, xq_new), each on its own 2 MiB pages. 0, or 1 (a size out of range, or
// xm_plan refused one).
fn xs_plan(kcap: u64, wcap: u64) -> u64 {
    if kcap < 16 || kcap > XS_CAPMAX || kcap & (kcap - 1) != 0 {
        return 1;
    }
    if wcap < 16 || wcap > XS_CAPMAX || wcap & (wcap - 1) != 0 {
        return 1;
    }
    if xm_plan(XM_R_KT, XS_KE * kcap, 2097152) != 0 {
        return 1;
    }
    if xm_plan(XM_R_KIX, 16 * kcap, 2097152) != 0 {
        return 1;
    }
    if xm_plan(XM_R_WR, XS_WE * wcap, 2097152) != 0 {
        return 1;
    }
    if xm_plan(XM_R_WO, 32 * wcap, 2097152) != 0 {
        return 1;
    }
    if xm_plan(XM_R_CTL, XS_CTLB, 2097152) != 0 {
        return 1;
    }
    return 0;
}

// Take the regions xs_plan planned, once xm_open mapped them (before any
// fork), with the same sizes. The caller becomes the owner. 0, or 1 (owner
// already, a size out of range, the plan not open or planned with other
// sizes; nothing taken).
fn xs_open(kcap: u64, wcap: u64) -> u64 {
    return xs_open_as(kcap, wcap, 0);
}

// As xs_open, for an owner forked later: with role != 0 nobody owns the
// regions until the process with that role (xe_ring.tl's xq_role, set by the
// topology right after its fork) calls xs_adopt once; the process that maps
// them (the supervisor) never owns them. Role 0: the caller, as xs_open.
fn xs_open_as(kcap: u64, wcap: u64, role: u64) -> u64 {
    if xs_wp0 != 0 || xm_isopen() == 0 {
        return 1;
    }
    if kcap < 16 || kcap > XS_CAPMAX || kcap & (kcap - 1) != 0 {
        return 1;
    }
    if wcap < 16 || wcap > XS_CAPMAX || wcap & (wcap - 1) != 0 {
        return 1;
    }
    let ctlb = XS_CTLB;
    if xm_len(XM_R_KT) != XS_KE * kcap || xm_len(XM_R_KIX) != 16 * kcap || xm_len(XM_R_WR) != XS_WE * wcap || xm_len(XM_R_WO) != 32 * wcap || xm_len(XM_R_CTL) != ctlb {
        return 1;
    }
    xs_kcap = kcap;
    xs_kt = xm_at(XM_R_KT, XS_KE * kcap);
    xs_icap = 2 * kcap;
    xs_ix = xm_at(XM_R_KIX, 16 * kcap);
    xs_fq = xs_pmap(16 * kcap);
    xs_fs = xs_pmap(8 * kcap);
    let c = 0;
    while c < 16 fuel 16 {
        xs_nx[c] = c;
        xs_fsc[c] = 0;
        c = c + 1;
    }
    // kid 0 is none: class 0 starts at 16
    xs_nx[0] = 16;
    xs_wcap = wcap;
    xs_ws = xm_at(XM_R_WR, XS_WE * wcap);
    xs_wo = xm_at(XM_R_WO, 32 * wcap);
    xs_ctlb = ctlb;
    xs_ctl = xm_at(XM_R_CTL, ctlb);
    xs_wp0 = xs_wof();
    xs_orole = role;
    if role == 0 {
        store64(xs_wp(), 1);
    }
    return 0;
}

// The owner role's process takes ownership (after its fork, once): 0, or 1
// when the regions were opened for another role (or none), this process
// has another role, or it owns them already. Its handle is its own copy of
// the MADV_WIPEONFORK page, so its later forks hold none either.
// ownership: adopting writes only the process's own handle page
@ensures(result <= 1)
@modifies()
@total fn xs_adopt(site: u64) -> u64 {
    if xs_wp0 == 0 || xs_orole == 0 || xq_role() != xs_orole {
        return 1;
    }
    let w = xs_wp();
    if load64(w) != 0 {
        return 1;
    }
    store64(w, 1);
    return 0;
}

// ---- the watermark ----

// The last block committed by both the stager and r3 (0: none yet).
@total fn xs_committed() -> u64 {
    return load64(xs_ctlp() + XS_C_DONE);
}

@modifies()
@total fn xs_set_committed(o: XsOwn, n: u64) -> u64 {
    store64(xs_ctlp() + XS_C_DONE, n);
    return 0;
}

// ---- the key table ----

@total fn xs_mix(h: u64, w: u64) -> u64 {
    let x = wmul(h ^ w, 0x9E3779B97F4A7C15);
    return x ^ (x >> 29);
}

// The index hash of (addr, slot, kind): never 0 in its high 32 bits.
@total @span(addr20, 20, slot32, 32) fn xk_hash(addr20: u64, slot32: u64, kind: u64) -> u64 {
    let h = xs_mix(kind, load64(addr20));
    h = xs_mix(h, load64(addr20 + 8));
    h = xs_mix(h, load8(addr20 + 16) | (load8(addr20 + 17) << 8) | (load8(addr20 + 18) << 16) | (load8(addr20 + 19) << 24));
    h = xs_mix(h, load64(slot32));
    h = xs_mix(h, load64(slot32 + 8));
    h = xs_mix(h, load64(slot32 + 16));
    h = xs_mix(h, load64(slot32 + 24));
    if h >> 32 == 0 {
        h = h | 4294967296;
    }
    return h;
}

@total @span(return, 32) fn xk_hown(kid: u64) -> u64 { return xk_ent(kid) + XS_K_HOWN; }
@total @span(return, 32) fn xk_hslot(kid: u64) -> u64 { return xk_ent(kid) + XS_K_HSLOT; }
@total @span(return, 32) fn xk_slot(kid: u64) -> u64 { return xk_ent(kid) + XS_K_SLOTB; }
@total @span(return, 20) fn xk_addr(kid: u64) -> u64 { return xk_ent(kid) + XS_K_ADDR; }
@total fn xk_kind(kid: u64) -> u64 { return load8(xk_ent(kid) + XS_K_KIND); }
@total fn xk_freed(kid: u64) -> u64 { return load64(xk_ent(kid) + XS_K_FREED); }

// 1 when kid may be given to a new key at a time block n is committed: it
// was freed (in block f != 0) and f <= n. The stager and r3 assert
// xk_reusable(kid, n) == 0 for every kid of a block n's range they hold.
@total fn xk_reusable(kid: u64, n: u64) -> u64 {
    let f = xk_freed(kid);
    if f != 0 && f <= n {
        return 1;
    }
    return 0;
}

@total @span(e, XS_KE, addr20, 20, slot32, 32) fn xk_same(e: u64, addr20: u64, slot32: u64, kind: u64) -> u64 {
    if load8(e + XS_K_KIND) != kind {
        return 0;
    }
    if load64(e + XS_K_ADDR) != load64(addr20) || load64(e + XS_K_ADDR + 8) != load64(addr20 + 8) || load8(e + XS_K_ADDR + 16) != load8(addr20 + 16) || load8(e + XS_K_ADDR + 17) != load8(addr20 + 17) || load8(e + XS_K_ADDR + 18) != load8(addr20 + 18) || load8(e + XS_K_ADDR + 19) != load8(addr20 + 19) {
        return 0;
    }
    if load64(e + XS_K_SLOTB) != load64(slot32) || load64(e + XS_K_SLOTB + 8) != load64(slot32 + 8) || load64(e + XS_K_SLOTB + 16) != load64(slot32 + 16) || load64(e + XS_K_SLOTB + 24) != load64(slot32 + 24) {
        return 0;
    }
    return 1;
}

// The index cell holding (addr, slot, kind)'s kid, else the empty cell its
// insert would take; xs_icap when neither lies within XS_PMAX cells of the
// key's home. Every indexed key lies within XS_PMAX of its home: an insert
// takes only such a cell (else the intern is refused, as a full table:
// at the index's load of at most 1/2 a run of 32 occupied cells is
// vanishingly rare), and a removal's backward shift only moves keys toward
// their homes; so a key not found within XS_PMAX is not indexed.
// budget: the static bound (XS_PMAX cells) over the programs that link
// it; cost-model target ~100 (one probe, ~1.5 cells at the index's load of
// 1/2)
@insns(5557)
@total @span(addr20, 20, slot32, 32) fn xk_cell(addr20: u64, slot32: u64, kind: u64) -> u64 {
    let h = xk_hash(addr20, slot32, kind);
    let tag = h >> 32;
    let m = wsub(xs_icap, 1);
    let c = h & m;
    let i = 0;
    while i < XS_PMAX && i < xs_icap fuel 32 {
        let v = load64(xs_icell(c));
        if v == 0 {
            return c;
        }
        if v >> 32 == tag && xk_same(xk_ent(v & 4294967295), addr20, slot32, kind) == 1 {
            return c;
        }
        c = wadd(c, 1) & m;
        i = i + 1;
    }
    return xs_icap;
}

// (addr, slot, kind)'s kid, 0 when xe holds no such key. Owner only (the
// index changes under the owner's interns and reclaims).
// budget: xk_cell plus the cell read; target ~100
@insns(5595)
@total @span(addr20, 20, slot32, 32) fn xk_find(o: XsOwn, addr20: u64, slot32: u64, kind: u64) -> u64 {
    let c = xk_cell(addr20, slot32, kind);
    if c >= xs_icap {
        return 0;
    }
    return load64(xs_icell(c)) & 4294967295;
}

// The kid of (addr, slot, kind), interned now when xe held no such key
// (kind XS_K_SLOT, or XS_K_ABAL for an account: every entry of that
// account's group, ABAL, ANONCE, ACH, ACC and DEL, names its one kid):
// its hashed owner and hashed slot computed once here (an account's slot is
// zero and its hashed slot stays zero). A freed kid not reclaimed yet is
// revived (its freed block cleared). 0 when the table (or the key's class)
// is full.
//
// Kid classes: a new key's kid has kid & 15 equal to the first nibble of
// its r3 trie key (the hashed slot for XS_K_SLOT, the hashed owner for an
// account), so r3's workers, partitioned by that nibble, pick their own
// entries out of a write set by kid alone (store/r3.tl, write-set ranges).
// Class c holds the kids c + 16 j (xs_kcap / 16 of them; class 0 starts
// at 16, kid 0 being none): a never-used one (xs_nx[c]) or one off the
// class's free stack (xs_fsc[c]).
@total fn xk_class(kind: u64) -> u64 {
    if kind == XS_K_SLOT {
        return xs_hs[0] >> 4;
    }
    return xs_hh[0] >> 4;
}

// budget: today's static bound over the programs that link it (7f5db682's
// computed keccak bounds; most of it keccak256's non-JIT fallback, whose
// bound is loose: the JIT path is 18,528 + 129 n a hash); target ~400
// (one probe, one 8-way keccak share)
@insns(7321558)
@total @span(addr20, 20, slot32, 32) fn xk_intern(o: XsOwn, addr20: u64, slot32: u64, kind: u64) -> u64 {
    if kind > XS_K_ABAL {
        return 0;
    }
    let c = xk_cell(addr20, slot32, kind);
    if c >= xs_icap {
        return 0;
    }
    let v = load64(xs_icell(c));
    let ctl = xs_ctlp();
    if v != 0 {
        let k = v & 4294967295;
        if xk_freed(k) != 0 {
            store64(xk_ent(k) + XS_K_FREED, 0);
            store64(ctl + XS_C_NV, wadd(load64(ctl + XS_C_NV), 1));
        }
        return k;
    }
    keccak256(addr20, 20, bufaddr(xs_hh));
    if kind == XS_K_SLOT {
        keccak256(slot32, 32, bufaddr(xs_hs));
    } else {
        xs_zero32(bufaddr(xs_hs));
    }
    let cl = xk_class(kind) & 15;
    let kid = 0;
    let fc = xs_fsc[cl];
    let nx = xs_nx[cl];
    if fc > 0 {
        fc = fc - 1;
        xs_fsc[cl] = fc;
        kid = load64(xs_fse(wadd(cl * (xs_kcap >> 4), fc)));
    } else if nx < xs_kcap {
        kid = nx;
        xs_nx[cl] = nx + 16;
    } else {
        return 0;
    }
    if kid == 0 || kid >= xs_kcap || (kid & 15) != cl {
        return 0;
    }
    let e = xk_ent(kid);
    xs_cp20(e + XS_K_ADDR, addr20);
    xs_cp32(e + XS_K_SLOTB, slot32);
    store8(e + XS_K_KIND, kind);
    store64(e + XS_K_FREED, 0);
    xs_cp32(e + XS_K_HOWN, bufaddr(xs_hh));
    xs_cp32(e + XS_K_HSLOT, bufaddr(xs_hs));
    let tag = xk_hash(addr20, slot32, kind) >> 32;
    store64(xs_icell(c), (tag << 32) | kid);
    store64(ctl + XS_C_NK, wadd(load64(ctl + XS_C_NK), 1));
    return kid;
}

// kid leaves xe's hot tier in block n (n >= 1): it keeps its keys and its
// index cell until block n is committed (xk_reclaim). 0, or 1 when the
// kid is already freed, n is 0 or n is below an earlier free's block.
@ensures(result <= 1)
@modifies(xs_fh, xs_flast)
@insns(102)
@total fn xk_free(o: XsOwn, kid: u64, n: u64) -> u64 {
    if n == 0 || xk_freed(kid) != 0 || n < xs_flast {
        return 1;
    }
    if wsub(xs_fh, xs_ft) >= xs_kcap {
        return 1;
    }
    store64(xk_ent(kid) + XS_K_FREED, n);
    let q = xs_fqe(xs_fh);
    store64(q, kid);
    store64(q + 8, n);
    xs_fh = wadd(xs_fh, 1);
    xs_flast = n;
    return 0;
}

// Remove index cell c (linear probing, backward shift: no tombstones).
@total fn xk_unindex(c: u64) -> u64 {
    let m = wsub(xs_icap, 1);
    let hole = c & m;
    let j = wadd(hole, 1) & m;
    let i = 0;
    while i < xs_icap fuel 536870912 {
        let v = load64(xs_icell(j));
        if v == 0 {
            break;
        }
        let k = v & 4294967295;
        let home = xk_hash(xk_addr(k), xk_slot(k), xk_kind(k)) & m;
        // v moves into the hole when the hole lies on its probe path from home
        let dj = wsub(j, home) & m;
        let dh = wsub(hole, home) & m;
        if dh < dj {
            store64(xs_icell(hole), v);
            hole = j;
        }
        j = wadd(j, 1) & m;
        i = i + 1;
    }
    store64(xs_icell(hole), 0);
    return 0;
}

// Give back every kid freed in a block <= n that was not revived since:
// its index cell removed, the kid onto the free stack. Called by the owner
// once the watermark reaches n. The kids reclaimed.
@total fn xk_reclaim(o: XsOwn, n: u64) -> u64 {
    let got = 0;
    let i = 0;
    while xs_ft < xs_fh && i < xs_kcap fuel 268435456 {
        let q = xs_fqe(xs_ft);
        let kid = load64(q);
        let f = load64(q + 8);
        if f > n {
            break;
        }
        xs_ft = wadd(xs_ft, 1);
        if xk_freed(kid) == f {
            let c = xk_cell(xk_addr(kid), xk_slot(kid), xk_kind(kid));
            if c < xs_icap {
                xk_unindex(c);
            }
            store64(xk_ent(kid) + XS_K_FREED, 0);
            // back onto its own class's stack (kid & 15 is the class)
            let cl = kid & 15;
            let fc = xs_fsc[cl];
            if fc < (xs_kcap >> 4) {
                store64(xs_fse(cl * (xs_kcap >> 4) + fc), kid);
                xs_fsc[cl] = fc + 1;
            }
            got = wadd(got, 1);
        }
        i = i + 1;
    }
    let ctl = xs_ctlp();
    store64(ctl + XS_C_NR, wadd(load64(ctl + XS_C_NR), got));
    return got;
}

// Keys interned (0), reclaimed (1), revived (2) so far.
@total fn xk_stat(i: u64) -> u64 {
    let ctl = xs_ctlp();
    if i == 0 {
        return load64(ctl + XS_C_NK);
    }
    if i == 1 {
        return load64(ctl + XS_C_NR);
    }
    return load64(ctl + XS_C_NV);
}

// ---- footprints (docs/HILLCLIMB.md 3.1) ----
//
// A general-tier op's keys known at admission: gen0's footprint functions
// (P_fp(op, c20, calldata, out, sl)) and imp_fp_call give an op's depth-0
// storage keys as 128-byte entries, slot 32 @0 | account 20 @32 | flags u64
// @56 (bits 0-1: class, 1 read, 2 additive, 3 exact; 8 written; 64 and 128
// an address key) | key words @64, @96. Each entry is interned here (one
// kid per key, so L's fill reads the cold tier for it before the tx is
// selected, and the write set names it), and its kid goes to kids with the
// entry's low flag byte at bits 32-39: the scheduler reads written (8) and
// the class there without the entry. The kids interned (an entry whose
// intern fails, the table full, gets kid 0 and stops the walk).
const XS_FPE = 128;
const XS_FP_SLOT = 0;
const XS_FP_ACCT = 32;
const XS_FP_FLAGS = 56;
const XS_FP_MAX = 48;     // entries of one op's footprint (6144 bytes, imp_fp_call's out)

// budget: XS_FP_MAX (48) interns at today's static bound
@insns(351436734)
@total @span(fp, 6144, kids, 384) @pre(n <= XS_FP_MAX) fn xk_intern_fp(o: XsOwn, fp: u64, n: u64, kids: u64) -> u64 {
    let i = 0;
    while i < n && i < XS_FP_MAX fuel 48 {
        let e = fp + XS_FPE * i;
        let kid = xk_intern(o, e + XS_FP_ACCT, e + XS_FP_SLOT, XS_K_SLOT);
        if kid == 0 {
            store64(kids + 8 * i, 0);
            return i;
        }
        store64(kids + 8 * i, kid | ((load64(e + XS_FP_FLAGS) & 255) << 32));
        i = i + 1;
    }
    return i;
}

// ---- the write set ----

@total fn xw_kid(i: u64) -> u64 { return load64(xw_ent(i) + XS_W_KK) & 4294967295; }
@total fn xw_kind(i: u64) -> u64 { return load64(xw_ent(i) + XS_W_KK) >> 32; }
@total @span(return, 32) fn xw_val(i: u64) -> u64 { return xw_ent(i) + XS_W_VAL; }

@total fn xw_head() -> u64 { return load64(xs_ctlp() + XS_C_HEAD); }
@total fn xw_tail() -> u64 { return load64(xs_ctlp() + XS_C_TAIL); }

// A block's range being written: opened by the owner, filled by xw_put
// (the owner's own entries, first) and xw_take (each shard's slice), closed
// by xw_end, which gives its entry count (its first index: xw_off).
session XwBlock {
    -> XwOpen by xw_begin;
    XwOpen: xw_put;
    XwOpen: xw_take;
    XwOpen -> by xw_end;
}

// Open block n's range (the token is n + 1; 0 when the ring is full).
// the owner opens a range: only its own range start moves
@modifies(xs_boff)
@insns(56)
@total fn xw_begin(o: XsOwn, n: u64) -> XwOpen {
    if wsub(xw_head(), xw_tail()) >= xs_wcap || n >= 18446744073709551615 {
        return 0;
    }
    xs_boff = xw_head();
    return n + 1;
}

// Append (kid, kind, value, old value) to the open range. 0, or 1 when
// the ring is full or kid or kind is out of range (nothing written).
// budget: today's static bound over the programs that link it; target 40
// per key (ws emit)
// an entry lands in the shared ring only: no owner state but the ring's head
@ensures(result <= 1)
@modifies()
@insns(174)
@total @span(val32, 32, old32, 32) fn xw_put(b: XwOpen, kid: u64, kind: u64, val32: u64, old32: u64) -> u64 {
    let h = xw_head();
    if wsub(h, xw_tail()) >= xs_wcap || kid == 0 || kid >= xs_kcap || kid > 4294967295 || kind > XS_K_MAX {
        return 1;
    }
    let e = xw_ent(h);
    store64(e + XS_W_KK, kid | (kind << 32));
    xs_cp32(e + XS_W_VAL, val32);
    xs_cp32(xw_oldp(h), old32);
    store64(xs_ctlp() + XS_C_HEAD, wadd(h, 1));
    return 0;
}

@modifies()
@insns(26)
@total fn xw_end(b: XwOpen) -> u64 {
    return wsub(xw_head(), xs_boff);
}

// The open (or last closed) range's first ring index.
@total fn xw_off() -> u64 {
    return xs_boff;
}

// Release every ring entry before index i (a committed or dropped block's
// range end). 0, or 1 when i is past the head or before the tail.
@ensures(result <= 1)
@modifies()
@total fn xw_release(o: XsOwn, i: u64) -> u64 {
    if i > xw_head() || i < xw_tail() {
        return 1;
    }
    store64(xs_ctlp() + XS_C_TAIL, i);
    return 0;
}

// ---- the shards' entries (on xq rings, src-tl/xe/xe_ring.tl) ----
//
// Each shard publishes its entries on its own SPSC ring, made before any
// fork with xq_new(cap, XS_SLE, the shard's role, L's role, 0): the shard
// reserves k slots (xq_reserve: session XqBatch), writes each with
// xw_se_set(xq_slot(p, f, i, XS_SLE), kid, kind, val32, old32) and
// publishes them at once (xq_pub); L copies them into the block's range
// with xw_take. A slot holds an XS_SE-byte entry (the 40-byte entry, then
// the old value at XS_S_OLD) in XS_SLE bytes, so no slot straddles a line.
const XS_SLE = 128;

// Write one shard entry into a ring slot. 0, or 1 when kid or kind is out
// of range (the slot is then a no-op entry, kid 0, which xw_take skips; the
// shard should not publish it).
// budget: today's static bound over the programs that link it; target 40
// per key (ws emit)
// a shard writes its ring slot and nothing of the owner's
@ensures(result <= 1)
@modifies()
@insns(92)
@total @span(e, XS_SLE, val32, 32, old32, 32) fn xw_se_set(e: u64, kid: u64, kind: u64, val32: u64, old32: u64) -> u64 {
    if kid == 0 || kid >= xs_kcap || kid > 4294967295 || kind > XS_K_MAX {
        store64(e + XS_W_KK, 0);
        return 1;
    }
    store64(e + XS_W_KK, kid | (kind << 32));
    xs_cp32(e + XS_W_VAL, val32);
    xs_cp32(e + XS_S_OLD, old32);
    return 0;
}

// Copy up to max of c's published entries into the open range, in their
// order, and release them. The entries copied; stops early when the
// range's ring is full (the rest stay published for the next call). A kid
// 0 entry is released and not copied.
@total fn xw_take(b: XwOpen, c: XqC, max: u64) -> u64 {
    let f = xq_peek(c, max);
    if f == 0 {
        return 0;
    }
    let n = xq_full_n(f);
    let got = 0;
    let i = 0;
    // bounded by max (a linear budget in it once the ring calls are)
    while i < max && i < n && i < 268435456 fuel 268435456 {
        let e = xq_at(c, f, i, XS_SLE);
        let kk = load64(e + XS_W_KK);
        if kk != 0 {
            if xw_put(b, kk & 4294967295, kk >> 32, e + XS_W_VAL, e + XS_S_OLD) != 0 {
                break;
            }
            got = wadd(got, 1);
        }
        i = i + 1;
    }
    xq_rel(c, f, i);
    return got;
}
