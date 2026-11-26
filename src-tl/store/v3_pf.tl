// v3_pf.tl: batched cold reads of the committed v2 state (docs/ENGINE.md
// 3 item 2, milestone M1), prefix v3p_. A batch names the keys a block or
// a transaction will read (accounts by address, slots by address and
// slot); v3p_run answers every one as store/v2.tl's v2_account and v2_slot
// would at that moment, but with one keccak256_many for every hashed key
// and one batched device read (store/v2_file_batch.tl: io_uring, pread
// fallback) for every page the batch needs, each read once:
//   1. hash: keccak(addr) and keccak(slot) of every key, one call;
//   2. resolve: the delta layers (store/v2_delta.tl, newest first, through
//      their union) answer a key they hold with no IO; else the page index
//      (store/v2_index.tl, in RAM) names its page: id and checksum. Page
//      ids are deduplicated (keys of one owner or one account page share
//      one read);
//   3. read: pages v2's own page cache holds (v2_pget's hit rule: same id,
//      checksum and kind) are copied, the rest read in one v2d_read_batch;
//   4. check: each page against its kind and the checksum its index entry
//      names (v2_pget's check). Only v3p_check makes a V3pPage (a sealed
//      token), and the decoders take one, so no record is decoded from a
//      page that failed or was never read; a failure is v2_corrupt(2)
//      (fail-stop exits 94, as every v2 read), and the key reads absent;
//   5. decode: the account record (v2_ar_out: eng_account's 136-byte
//      layout) or the slot value (32 bytes), with a status per key.
// v2 reads pages with buffered pread64 (store/v2_file.tl, no O_DIRECT)
// into a per-process direct-mapped cache of the last 8,192 verified pages
// (v2_pget); the ring reads buffered too (IORING_OP_READ), so a batch also
// warms the OS page cache. v3p_warm 1 puts the pages it read into v2's
// cache as v2_pget would.
//
// API: v3p_reset(); v3p_acct(addr20) / v3p_slot(addr20, slot32): the
// key's index (V3P_NONE when the batch is full); v3p_run(): the pages read
// from the device; then per index v3p_out_acct(i, dst136) (v2_account's
// contract: 1 and dst, or 0 and dst untouched), v3p_out_slot(i, out32)
// (v2_slot's: 1/0, out zero when absent), v3p_status(i) (V3P_* bits), and
// v3p_hkp(i), v3p_hsp(i), v3p_valp(i) (the hashed keys and the value, for
// a record table that keeps hashed keys).
//
// Checked: every buffer is a span global of constant size (v3p_init,
// mapped NORESERVE), read through accessors that halt outside it.

const V3P_CAP = 16384;            // keys per batch
const V3P_KE = 320;               // a key: 0 kind | 8 status | 16 page slot + 1 | 32 addr (20) | 64 slot | 96 hk | 128 hs | 160 value (136)
const V3P_KB = 5242880;           // V3P_CAP * V3P_KE
const V3P_PCAP = 16384;           // distinct pages per batch (one per key at most)
const V3P_PE = 48;                // a page: 0 pid | 8 cs | 16 kind | 24 area index | 32 state | 40 dedupe cell
const V3P_PB = 786432;            // V3P_PCAP * V3P_PE
const V3P_AB = 67108864;          // V3P_PCAP * 4096: the page area
const V3P_OB = 131072;            // V3P_PCAP * 8: device offsets
const V3P_HCAP = 32768;           // dedupe cells: (page slot + 1) << 32 | pid, 0 empty
const V3P_HB = 262144;            // V3P_HCAP * 8
const V3P_MCAP = 32768;           // keccak messages: two per slot key
const V3P_MB = 262144;            // V3P_MCAP * 8
const V3P_DECB = 1048576;         // a decoded FA page (PF_AR records)
const V3P_HALT = 86;
const V3P_NONE = 18446744073709551615;

const V3P_ACCT = 1;
const V3P_SLOT = 2;
// status bits
const V3P_PRESENT = 1;            // the key exists (a slot: a nonzero value)
const V3P_LAYER = 2;              // a delta layer answered it (no page)
const V3P_PAGE = 4;               // its page answered it
const V3P_PCHIT = 8;              // that page came from v2's page cache
const V3P_BAD = 16;               // its page failed its check: absent (v2_corrupt)
const V3P_NOSTORE = 32;           // no store open: absent

// page states
const V3P_PG_IO = 0;
const V3P_PG_PC = 1;
const V3P_PG_OK = 2;
const V3P_PG_BAD = 3;

sealed V3pPage = v3p_check;

var v3p_ready: u64;
var v3p_ke: u64;                  // V3P_KB
var v3p_pp: u64;                  // V3P_PB
var v3p_area: u64;                // V3P_AB
var v3p_offs: u64;                // V3P_OB
var v3p_ht: u64;                  // V3P_HB
var v3p_ms: u64;                  // V3P_MB: message addresses
var v3p_ml: u64;                  // V3P_MB: lengths
var v3p_md: u64;                  // V3P_MB: digest addresses
var v3p_dec: u64;                 // V3P_DECB
@capacity(16384, drop) var v3p_n: u64;
@capacity(16384, fatal) var v3p_np: u64;
var v3p_decs: u64;                // page slot + 1 whose records v3p_dec holds
var v3p_warm: u64;                // 1: pages read go into v2's page cache too
var v3p_nopc: u64;                // 1: never take a page from v2's page cache
var v3p_canary: u64;              // tests/store/v3_pf.sh: 1 the layers ignored, 2 a layer's wipe ignored
var v3p_batches: u64;
var v3p_keys: u64;
var v3p_layer: u64;               // keys a layer answered
var v3p_pages: u64;               // distinct pages needed
var v3p_shared: u64;              // keys whose page another key of the batch needed too
var v3p_pchits: u64;
var v3p_ios: u64;                 // pages read from the device
var v3p_bad: u64;                 // pages that failed their check
var v3p_short: u64;               // pages the device could not read whole

@total fn v3p_halt(code: u64) -> u64 {
    exit(code);
    return 0;
}

@once fn v3p_init() -> u64 {
    if v3p_ready == 1 {
        return 0;
    }
    v3p_ke = mpt_block(V3P_KB, 1);
    v3p_pp = mpt_block(V3P_PB, 1);
    v3p_area = mpt_block(V3P_AB, 1);
    v3p_offs = mpt_block(V3P_OB, 1);
    v3p_ht = mpt_block(V3P_HB, 1);
    v3p_ms = mpt_block(V3P_MB, 1);
    v3p_ml = mpt_block(V3P_MB, 1);
    v3p_md = mpt_block(V3P_MB, 1);
    v3p_dec = mpt_block(V3P_DECB, 1);
    v3p_ready = 1;
    return 0;
}

// --- accessors ------------------------------------------------------------------

@span(return, V3P_KE) fn v3p_kp(i: u64) -> u64 {
    if v3p_ke == 0 || i >= V3P_CAP {
        exit(V3P_HALT);
    }
    return mpt_sl(v3p_ke, V3P_KB, i * V3P_KE, V3P_KE);
}

@span(return, V3P_PE) fn v3p_ppp(j: u64) -> u64 {
    if v3p_pp == 0 || j >= V3P_PCAP {
        exit(V3P_HALT);
    }
    return mpt_sl(v3p_pp, V3P_PB, j * V3P_PE, V3P_PE);
}

@span(return, 4096) fn v3p_areap(a: u64) -> u64 {
    if v3p_area == 0 || a >= V3P_PCAP {
        exit(V3P_HALT);
    }
    return mpt_sl(v3p_area, V3P_AB, a * 4096, 4096);
}

@span(return, PF_AR) fn v3p_decp(i: u64) -> u64 {
    if v3p_dec == 0 || i >= 5041 {
        exit(V3P_HALT);
    }
    return mpt_sl(v3p_dec, V3P_DECB, i * PF_AR, PF_AR);
}

fn v3p_count() -> u64 {
    return v3p_n;
}

fn v3p_kind(i: u64) -> u64 {
    return pf_r64(v3p_kp(i), V3P_KE, 0);
}

fn v3p_status(i: u64) -> u64 {
    return pf_r64(v3p_kp(i), V3P_KE, 8);
}

fn v3p_st_or(i: u64, bits: u64) -> u64 {
    let e = v3p_kp(i);
    pf_w64(e, V3P_KE, 8, pf_r64(e, V3P_KE, 8) | bits);
    return 0;
}

@span(return, 20) fn v3p_addrp(i: u64) -> u64 {
    return mpt_sl(v3p_kp(i), V3P_KE, 32, 20);
}

@span(return, 32) fn v3p_slotp(i: u64) -> u64 {
    return mpt_sl(v3p_kp(i), V3P_KE, 64, 32);
}

@span(return, 32) fn v3p_hkp(i: u64) -> u64 {
    return mpt_sl(v3p_kp(i), V3P_KE, 96, 32);
}

@span(return, 32) fn v3p_hsp(i: u64) -> u64 {
    return mpt_sl(v3p_kp(i), V3P_KE, 128, 32);
}

// The account (136 bytes, eng_account's layout) or the slot value (its
// first 32 bytes); zero when absent.
@span(return, 136) fn v3p_valp(i: u64) -> u64 {
    return mpt_sl(v3p_kp(i), V3P_KE, 160, 136);
}

// --- a batch --------------------------------------------------------------------

// An empty batch (the dedupe cells the last one used cleared).
fn v3p_reset() -> u64 {
    v3p_init();
    if v3p_ht == 0 {
        return v3p_halt(V3P_HALT);
    }
    let j = 0;
    while j < v3p_np && j < V3P_PCAP fuel V3P_PCAP {
        let c = pf_r64(v3p_ppp(j), V3P_PE, 40);
        if c < V3P_HCAP {
            pf_w64(v3p_ht, V3P_HB, c * 8, 0);
        }
        j = j + 1;
    }
    v3p_n = 0;
    v3p_np = 0;
    v3p_decs = 0;
    return 0;
}

fn v3p_add(kind: u64) -> u64 {
    v3p_init();
    if v3p_n >= V3P_CAP {
        return V3P_NONE;
    }
    let i = v3p_n;
    v3p_n = v3p_n + 1;
    let e = v3p_kp(i);
    pf_zero(e, V3P_KE);
    pf_w64(e, V3P_KE, 0, kind);
    return i;
}

// Account addr into the batch: its index, or V3P_NONE when it is full.
@span(addr, 20) fn v3p_acct(addr: u64) -> u64 {
    let i = v3p_add(V3P_ACCT);
    if i == V3P_NONE {
        return V3P_NONE;
    }
    rlp_copy_from(v3p_kp(i), V3P_KE, 32, addr, 20, 0, 20);
    return i;
}

// Slot (addr, slot) into the batch: its index, or V3P_NONE when it is full.
@span(addr, 20, slot, 32) fn v3p_slot(addr: u64, slot: u64) -> u64 {
    let i = v3p_add(V3P_SLOT);
    if i == V3P_NONE {
        return V3P_NONE;
    }
    let e = v3p_kp(i);
    rlp_copy_from(e, V3P_KE, 32, addr, 20, 0, 20);
    rlp_copy_from(e, V3P_KE, 64, slot, 32, 0, 32);
    return i;
}

// 1. keccak(addr) and keccak(slot) of every key, in one keccak256_many.
fn v3p_hash() -> u64 {
    if v3p_ms == 0 || v3p_ml == 0 || v3p_md == 0 {
        return v3p_halt(V3P_HALT);
    }
    let m = 0;
    let i = 0;
    while i < v3p_n && i < V3P_CAP fuel V3P_CAP {
        let e = v3p_kp(i);
        if m > V3P_MCAP - 2 {
            return v3p_halt(V3P_HALT);
        }
        pf_w64(v3p_ms, V3P_MB, m * 8, e + 32);
        pf_w64(v3p_ml, V3P_MB, m * 8, 20);
        pf_w64(v3p_md, V3P_MB, m * 8, e + 96);
        m = m + 1;
        if pf_r64(e, V3P_KE, 0) == V3P_SLOT {
            pf_w64(v3p_ms, V3P_MB, m * 8, e + 64);
            pf_w64(v3p_ml, V3P_MB, m * 8, 32);
            pf_w64(v3p_md, V3P_MB, m * 8, e + 128);
            m = m + 1;
        }
        i = i + 1;
    }
    if m > 0 {
        keccak256_many(m, v3p_ms, v3p_ml, v3p_md);
    }
    return 0;
}

// The batch's page slot for page pid (checksum cs, kind): an existing one
// when another key needs the same page, else a new one.
fn v3p_page(pid: u64, cs: u64, kind: u64) -> u64 {
    if v3p_ht == 0 {
        return v3p_halt(V3P_HALT);
    }
    let h = (wmul(pid, 0x9E3779B97F4A7C15) >> 49) & (V3P_HCAP - 1);
    let t = 0;
    while t < V3P_HCAP fuel V3P_HCAP {
        let c = pf_r64(v3p_ht, V3P_HB, h * 8);
        if c == 0 {
            if v3p_np >= V3P_PCAP {
                return v3p_halt(V3P_HALT);
            }
            let j = v3p_np;
            v3p_np = v3p_np + 1;
            let p = v3p_ppp(j);
            pf_w64(p, V3P_PE, 0, pid);
            pf_w64(p, V3P_PE, 8, cs);
            pf_w64(p, V3P_PE, 16, kind);
            pf_w64(p, V3P_PE, 24, 0);
            pf_w64(p, V3P_PE, 32, V3P_PG_IO);
            pf_w64(p, V3P_PE, 40, h);
            pf_w64(v3p_ht, V3P_HB, h * 8, ((j + 1) << 32) | pid);
            return j;
        }
        if (c & 0xFFFFFFFF) == pid {
            let j2 = wsub(c >> 32, 1);
            let p2 = v3p_ppp(j2);
            if pf_r64(p2, V3P_PE, 8) == cs && pf_r64(p2, V3P_PE, 16) == kind {
                v3p_shared = wadd(v3p_shared, 1);
                return j2;
            }
        }
        h = (h + 1) & (V3P_HCAP - 1);
        t = t + 1;
    }
    return v3p_halt(V3P_HALT);
}

// Key i's page, named by index entry x: its slot, or the key reads absent
// when the entry is out of range (v2_pget's corruption check).
fn v3p_need(i: u64, x: u64, kind: u64) -> u64 {
    let pid = v2x_pid(x);
    let cs = v2x_cs(x);
    if pid < 2 || pid >= v2_np || pid > 4294967295 || cs > 4294967295 {
        v2_corrupt(2);
        v3p_st_or(i, V3P_BAD);
        return 0;
    }
    let j = v3p_page(pid, cs, kind);
    pf_w64(v3p_kp(i), V3P_KE, 16, wadd(j, 1));
    v3p_st_or(i, V3P_PAGE);
    return 0;
}

// 2. Key i against the layers, else the index: answered, or its page named.
fn v3p_resolve(i: u64) -> u64 {
    let e = v3p_kp(i);
    if v2_isopen == 0 {
        pf_w64(e, V3P_KE, 8, V3P_NOSTORE);
        return 0;
    }
    let hk = mpt_sl(e, V3P_KE, 96, 32);
    if pf_r64(e, V3P_KE, 0) == V3P_ACCT {
        if v2l_on() == 1 && v3p_canary != 1 {
            let f = v2l_acct(hk);
            if f == 1 {
                v2_ar_out(mpt_sl(bufaddr(v2_rec), 256, 0, PF_AR), mpt_sl(e, V3P_KE, 160, 136));
                pf_w64(e, V3P_KE, 8, V3P_PRESENT | V3P_LAYER);
                v3p_layer = wadd(v3p_layer, 1);
                return 0;
            }
            if f == 2 {
                pf_w64(e, V3P_KE, 8, V3P_LAYER);
                v3p_layer = wadd(v3p_layer, 1);
                return 0;
            }
        }
        let pos = v2x_find(V2X_FA, 0, v2_k8(hk));
        if pos == V2X_NONE {
            return 0;
        }
        return v3p_need(i, v2x_at(V2X_FA, pos), PF_FA);
    }
    let hs = mpt_sl(e, V3P_KE, 128, 32);
    let val = mpt_sl(e, V3P_KE, 160, 32);
    if v2l_on() == 1 && v3p_canary != 1 && v2l_slot(hk, hs, val) == 1 && (v3p_canary != 2 || v2_z32(val) == 0) {
        pf_w64(e, V3P_KE, 8, V3P_LAYER | (1 - v2_z32(val)));
        v3p_layer = wadd(v3p_layer, 1);
        return 0;
    }
    let k1 = v2_k8(hk);
    let pos2 = v2x_find(V2X_FS, k1, v2_k8(hs));
    if pos2 == V2X_NONE {
        return 0;
    }
    let x = v2x_at(V2X_FS, pos2);
    if v2x_k1(x) != k1 {
        return 0;
    }
    return v3p_need(i, x, PF_FS);
}

// 3. The batch's pages: from v2's page cache when it holds them, the rest
// in one device batch (offsets and area slots 0..m), then 4. each checked.
fn v3p_read() -> u64 {
    let np = v3p_np;
    if np > V3P_PCAP || v3p_offs == 0 || v3p_area == 0 {
        return v3p_halt(V3P_HALT);
    }
    let m = 0;
    let j = 0;
    while j < np fuel V3P_PCAP {
        let p = v3p_ppp(j);
        let pid = pf_r64(p, V3P_PE, 0);
        let st = V3P_PG_IO;
        if v3p_nopc == 0 && v2_pc != 0 {
            let s = pid & (V2_PCN - 1);
            if v2_pc_tag(s) == ((pid << 32) | pf_r64(p, V3P_PE, 8)) && pf_r8(v2_pcp(s), 4096, 0) == pf_r64(p, V3P_PE, 16) {
                st = V3P_PG_PC;
            }
        }
        pf_w64(p, V3P_PE, 32, st);
        if st == V3P_PG_IO {
            if m >= V3P_PCAP {
                return v3p_halt(V3P_HALT);
            }
            pf_w64(p, V3P_PE, 24, m);
            pf_w64(v3p_offs, V3P_OB, m * 8, wmul(pid, 4096));
            m = m + 1;
        }
        j = j + 1;
    }
    let a = m;
    j = 0;
    while j < np fuel V3P_PCAP {
        let p2 = v3p_ppp(j);
        if pf_r64(p2, V3P_PE, 32) == V3P_PG_PC {
            if a >= V3P_PCAP {
                return v3p_halt(V3P_HALT);
            }
            let s2 = pf_r64(p2, V3P_PE, 0) & (V2_PCN - 1);
            pf_w64(p2, V3P_PE, 24, a);
            rlp_copy_from(v3p_areap(a), 4096, 0, v2_pcp(s2), 4096, 0, 4096);
            v3p_pchits = wadd(v3p_pchits, 1);
            a = a + 1;
        }
        j = j + 1;
    }
    if m > 0 {
        let bad = v2d_read_batch(v3p_offs, v3p_area, V3P_AB, m);
        v3p_short = wadd(v3p_short, bad);
        v3p_ios = wadd(v3p_ios, m);
        v2_reads = wadd(v2_reads, m);
    }
    j = 0;
    while j < np fuel V3P_PCAP {
        let p3 = v3p_ppp(j);
        let pg = v3p_areap(pf_r64(p3, V3P_PE, 24));
        let pid3 = pf_r64(p3, V3P_PE, 0);
        let cs3 = pf_r64(p3, V3P_PE, 8);
        let st3 = pf_r64(p3, V3P_PE, 32);
        if pf_page_ok(pg, 4096, pf_r64(p3, V3P_PE, 16)) == 0 || pf_r32(pg, 4096, 12) != cs3 {
            pf_w64(p3, V3P_PE, 32, V3P_PG_BAD);
            v3p_bad = wadd(v3p_bad, 1);
            v2_corrupt(2);
        } else {
            if st3 == V3P_PG_IO && v3p_warm == 1 && v2_pc != 0 {
                let s3 = pid3 & (V2_PCN - 1);
                rlp_copy_from(v2_pcp(s3), 4096, 0, pg, 4096, 0, 4096);
                v2_pc_set(s3, (pid3 << 32) | cs3);
            }
            if st3 == V3P_PG_PC {
                pf_w64(p3, V3P_PE, 32, V3P_PG_OK + 16);
            } else {
                pf_w64(p3, V3P_PE, 32, V3P_PG_OK);
            }
        }
        j = j + 1;
    }
    v3p_pages = wadd(v3p_pages, np);
    return m;
}

// Page slot j as a checked page: j + 1, or 0 when it failed its check or
// was never read (the only maker of a V3pPage).
fn v3p_check(j: u64) -> V3pPage {
    if j >= v3p_np {
        return 0;
    }
    let st = pf_r64(v3p_ppp(j), V3P_PE, 32);
    if st != V3P_PG_OK && st != V3P_PG_OK + 16 {
        return 0;
    }
    let ok: V3pPage = j + 1;
    return ok;
}

@span(return, 4096) fn v3p_pg(ok: V3pPage) -> u64 {
    return v3p_areap(pf_r64(v3p_ppp(wsub(ok, 1)), V3P_PE, 24));
}

// The FA page's records decoded into v3p_dec (once per page): the count,
// or PF_BAD.
fn v3p_fa(ok: V3pPage) -> u64 {
    if v3p_decs == ok {
        return pf_n(v3p_pg(ok), 4096);
    }
    v3p_decs = 0;
    if v3p_dec == 0 {
        return v3p_halt(V3P_HALT);
    }
    let d = pf_fa_decode_v(v3p_pg(ok), 4096, v3p_dec, V3P_DECB);
    if d != PF_BAD {
        v3p_decs = ok;
    }
    return d;
}

// 5. Key i's record from its checked page.
fn v3p_finish(i: u64) -> u64 {
    let e = v3p_kp(i);
    let ps = pf_r64(e, V3P_KE, 16);
    if pf_r64(e, V3P_KE, 8) & V3P_PAGE == 0 || ps == 0 {
        return 0;
    }
    let ok = v3p_check(ps - 1);
    if ok == 0 {
        v3p_st_or(i, V3P_BAD);
        return 0;
    }
    if pf_r64(v3p_ppp(ps - 1), V3P_PE, 32) == V3P_PG_OK + 16 {
        v3p_st_or(i, V3P_PCHIT);
    }
    let hk = mpt_sl(e, V3P_KE, 96, 32);
    if pf_r64(e, V3P_KE, 0) == V3P_ACCT {
        let d = v3p_fa(ok);
        if d == PF_BAD {
            v2_corrupt(2);
            v3p_st_or(i, V3P_BAD);
            return 0;
        }
        let k = 0;
        while k < d && k < 5041 fuel 5041 {
            let ar = v3p_decp(k);
            if v2_eq32(ar, hk) == 1 {
                v2_ar_out(ar, mpt_sl(e, V3P_KE, 160, 136));
                v3p_st_or(i, V3P_PRESENT);
                return 0;
            }
            k = k + 1;
        }
        return 0;
    }
    let pg = v3p_pg(ok);
    if pf_cmp(mpt_sl(pg, 4096, 16, 32), hk) != 1 {
        v2_corrupt(2);
        v3p_st_or(i, V3P_BAD);
        return 0;
    }
    let val = mpt_sl(e, V3P_KE, 160, 32);
    let f = pf_fs_find(pg, 4096, mpt_sl(e, V3P_KE, 128, 32), val);
    if f == PF_BAD {
        v2_corrupt(2);
        v2_zero32(val);
        v3p_st_or(i, V3P_BAD);
        return 0;
    }
    if f == 1 {
        v3p_st_or(i, V3P_PRESENT);
    }
    return 0;
}

// Answers every key of the batch: the pages read from the device.
fn v3p_run() -> u64 {
    v3p_init();
    v3p_batches = wadd(v3p_batches, 1);
    v3p_keys = wadd(v3p_keys, v3p_n);
    v3p_hash();
    let i = 0;
    while i < v3p_n && i < V3P_CAP fuel V3P_CAP {
        v3p_resolve(i);
        i = i + 1;
    }
    let m = 0;
    if v3p_np > 0 {
        m = v3p_read();
    }
    i = 0;
    while i < v3p_n && i < V3P_CAP fuel V3P_CAP {
        v3p_finish(i);
        i = i + 1;
    }
    return m;
}

// Key i as v2_account answers it: 1 and the record at dst, or 0 (dst
// untouched).
@span(dst, 136) fn v3p_out_acct(i: u64, dst: u64) -> u64 {
    if v3p_status(i) & V3P_PRESENT == 0 {
        return 0;
    }
    rlp_copy_from(dst, 136, 0, v3p_valp(i), 136, 0, 136);
    return 1;
}

// Key i as v2_slot answers it: 1 or 0, the value at out (zero when absent).
@span(out, 32) fn v3p_out_slot(i: u64, out: u64) -> u64 {
    if v3p_status(i) & V3P_PRESENT == 0 {
        v2_zero32(out);
        return 0;
    }
    rlp_copy_from(out, 32, 0, v3p_valp(i), 136, 0, 32);
    return 1;
}

@total fn v3p_stat(k: u64) -> u64 {
    if k == 0 {
        return v3p_batches;
    }
    if k == 1 {
        return v3p_keys;
    }
    if k == 2 {
        return v3p_layer;
    }
    if k == 3 {
        return v3p_pages;
    }
    if k == 4 {
        return v3p_shared;
    }
    if k == 5 {
        return v3p_pchits;
    }
    if k == 6 {
        return v3p_ios;
    }
    if k == 7 {
        return v3p_bad;
    }
    if k == 8 {
        return v3p_short;
    }
    return 0;
}
