
import re
p='src-tl/node/state_disk3_hot.tl'
s=open(p).read()
s=s.replace("""const D3HF_M = 25169920;            // a 4096-byte header and two buffers""",
"""const D3HF_M = 31465472;            // a 4096-byte header and two buffers, then the dump channel (D3HD_O)""",1)
anchor="""fn d3hf_poll() -> u64 {"""
dump = '''// --- the dump: every ring index's hash and seen value, for xe's arenas ---------
//
// xe's x3 cache holds the ring and the seen set exact once every ring slot
// is held in its epoch (xe/xe_x4.tl x4_covered: then x3_ring_need reads
// nothing on the validator's thread). Over disk3 the whole ring is 3M slots
// and their hashes' seen entries, so the node does not read it; the FEEDER
// does instead (xe/xe_x3r.tl), from these tables, a window of indices a
// request: per index i the tuple (i + 1, h = ring[i], seen[h]), the seen
// value from the seen table (zero when it names no entry for h: d3h's
// invariant, seen[h] is nonzero only while the table names it). The channel
// lives in the feeder's mapping past its two buffers (D3HD_O): a header,
// then one buffer, one request at a time (the node writes the request
// words, the feeder the tuples, the answer words and the done word last).
//
// What the answer is. The feeder reads the readers' words
// (node/state_disk3_rds.tl, d3rs_hd) first: the generation g0 (even and
// nonzero), held 1, S (the table's epoch) and P (the committed ring pointer
// the tables hold); then the tuples; then the generation again. Only when
// it is g0 does it answer 1 with S and P: the tables did not change while
// it read them, so every tuple is C(ring[i]) and C(seen[ring[i]]) of the
// still tables C, the committed values at S (d3rs's argument (1)), with P
// their ring pointer. Else it answers 2 (not still: ask again). The node
// takes from them only what the commits after S cannot have changed
// (xe/xe_x3r.tl: no slot in P .. its pointer, no hash that has a cell).
// Racing reads are memory safe as the readers' are (bounded probes, span
// checked; an entry index is checked below D3H_CAP).
//
// header (at D3HD_O): 0 request number (node) | 8 its first index | 16 its
// count | 64 the last request done (feeder) | 72 its answer (1 still, 2
// not) | 80 S | 88 P | 96 tuples written.
const D3HD_O = 25169920;            // the dump channel in the feeder's mapping
const D3HD_N = 65536;               // indices one request covers at most
const D3HD_TE = 96;                 // 0 i + 1 | 32 h | 64 seen[h]
const D3HD_BB = 6291456;            // the buffer: D3HD_N * D3HD_TE

var d3hd_seq: u64;                  // the node's last request (0: none)
var d3hd_nreq: u64;                 // requests made, answers not still
var d3hd_nns: u64;
var d3hd_hk: [u8; 32];              // the feeder's: a seen slot's keccak
var d3hd_sr: [u8; 32];              // and the seen slot

@span(return, 128) fn d3hd_hdr() -> u64 {
    return mpt_sl(d3hf_tab(), D3HF_M, D3HD_O, 128);
}

@span(return, D3HD_TE) fn d3hd_t(j: u64) -> u64 {
    if j >= D3HD_N {
        exit(75);
    }
    return mpt_sl(d3hf_tab(), D3HF_M, D3HD_O + 4096 + j * D3HD_TE, D3HD_TE);
}

// In the feeder: n tuples from ring index i0 on, and the answer words.
fn d3hd_fill(i0: u64, n: u64) -> u64 {
    let w = d3rs_hd();
    let hd = d3hd_hdr();
    let g0 = pf_r64(w, 64, 0);
    let held = pf_r64(w, 64, 8);
    let s0 = pf_r64(w, 64, 16);
    let p0 = pf_r64(w, 64, 24);
    if g0 == 0 || (g0 & 1) == 1 || held != 1 || i0 >= D3H_CAP {
        pf_w64(hd, 128, 96, 0);
        pf_w64(hd, 128, 72, 2);
        return 0;
    }
    let hk = bufaddr(d3hd_hk);
    let sr = bufaddr(d3hd_sr);
    let i = i0;
    let j = 0;
    while j < n && j < D3HD_N fuel D3HD_N {
        let t = d3hd_t(j);
        pf_w64(t, D3HD_TE, 0, i + 1);
        let h = mpt_sl(t, D3HD_TE, 32, 32);
        v3t_cp32(h, 32, 0, d3h_rv(i), 32, 0);
        v3t_z32(t, D3HD_TE, 64);
        if v3t_zero(h) == 0 {
            d3h_sslot(h, sr);
            st_keccak256(sr, 32, hk);
            let e = v2q_get(d3h_q(), D3H_QB, hk);
            if e != V2_NONE && e < D3H_CAP {
                v3t_cp32(t, D3HD_TE, 64, d3h_svv(e), 32, 0);
            }
        }
        i = i + 1;
        if i >= D3H_CAP {
            i = 0;
        }
        j = j + 1;
    }
    pf_w64(hd, 128, 80, s0);
    pf_w64(hd, 128, 88, p0);
    pf_w64(hd, 128, 96, j);
    if pf_r64(w, 64, 0) != g0 {
        pf_w64(hd, 128, 72, 2);
        return 0;
    }
    pf_w64(hd, 128, 72, 1);
    return 0;
}

// In the feeder's loop: a new dump request served, then its number
// published (after the tuples and the answer). The last one done, or done.
fn d3hd_serve(done: u64) -> u64 {
    let hd = d3hd_hdr();
    let s = pf_r64(hd, 128, 0);
    if s == 0 || s == done {
        return done;
    }
    d3hd_fill(pf_r64(hd, 128, 8), pf_r64(hd, 128, 16));
    pf_w64(hd, 128, 64, s);
    return s;
}

// The node (the store's owner, tables held, the feeder on): request n
// tuples from ring index i0 on. 1 when asked, 0 when it cannot be (not
// held, a pre-T11 ring, a request still out).
fn d3hd_req(i0: u64, n: u64) -> u64 {
    if d3h_st == 3 && d3h_me() == 1 {
        d3h_poll(0);
    }
    if d3hf_mem == 0 || d3h_st != 1 || d3h_me() == 0 || st_fork_rd == 3 || d3h_small == 1 {
        return 0;
    }
    if i0 >= D3H_CAP || n == 0 || n > D3HD_N {
        return 0;
    }
    let hd = d3hd_hdr();
    if d3hd_seq != 0 && pf_r64(hd, 128, 64) != d3hd_seq {
        return 0;
    }
    pf_w64(hd, 128, 8, i0);
    pf_w64(hd, 128, 16, n);
    d3hd_seq = wadd(d3hd_seq, 1);
    d3hd_nreq = wadd(d3hd_nreq, 1);
    pf_w64(hd, 128, 0, d3hd_seq);
    return 1;
}

// The node: the last request's answer: 0 not done yet (or none out), 1
// done and still (tuples d3hd_t(0 .. d3hd_cnt() - 1), d3hd_ptr() their
// P), 2 done but not still, or the tables not held since (ask again).
fn d3hd_get() -> u64 {
    if d3hf_mem == 0 || d3hd_seq == 0 {
        return 0;
    }
    let hd = d3hd_hdr();
    if pf_r64(hd, 128, 64) != d3hd_seq {
        return 0;
    }
    if d3h_st != 1 || pf_r64(hd, 128, 72) != 1 {
        d3hd_nns = wadd(d3hd_nns, 1);
        return 2;
    }
    return 1;
}

fn d3hd_cnt() -> u64 {
    return pf_r64(d3hd_hdr(), 128, 96);
}

fn d3hd_ptr() -> u64 {
    return pf_r64(d3hd_hdr(), 128, 88);
}

'''
assert anchor in s
s=s.replace(anchor, dump+anchor,1)
old="""    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    let it = 0;
    while it < 4611686018427387904 fuel 4611686018427387904 {
        if pf_r64(h, 128, 24) != 0 {
            return 0;
        }
        let s = pf_r64(h, 128, 0);
        if s != 0 && s != done {
            d3hf_fill(s & 1, pf_r64(h, 128, 8), pf_r64(h, 128, 16));
            done = s;
            pf_w64(h, 128, 64, s);
        } else {
            v2wd_nap(1000);
        }"""
new="""    let h = d3hf_hdr();
    let done = pf_r64(h, 128, 64);
    let dd = pf_r64(d3hd_hdr(), 128, 64);
    let it = 0;
    while it < 4611686018427387904 fuel 4611686018427387904 {
        if pf_r64(h, 128, 24) != 0 {
            return 0;
        }
        let s = pf_r64(h, 128, 0);
        let d2 = d3hd_serve(dd);
        if s != 0 && s != done {
            d3hf_fill(s & 1, pf_r64(h, 128, 8), pf_r64(h, 128, 16));
            done = s;
            pf_w64(h, 128, 64, s);
        } else if d2 == dd {
            v2wd_nap(1000);
        }
        dd = d2;"""
assert old in s
s=s.replace(old,new,1)
open(p,'w').write(s)
