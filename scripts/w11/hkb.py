
p='src-tl/xe/xe_x3.tl'
s=open(p).read()
def rep(a,b,c=1):
    global s
    assert s.count(a)==c,(s.count(a),a[:80]); s=s.replace(a,b)
# globals + helpers before x3_ring_need
rep("fn x3_ring_need(nc: u64) -> u64 {\n","""// TL_X3_HKB (default 0; 1 on): x3_ring_need hashes the 32-byte keys of
// the slots it reads (the ring slots' keys, the evicted hashes' seen keys,
// the candidates' seen keys) to their trie keys in keccak256_many batches
// before the reads, and offers each to the store as the hint its next
// keccak takes (store/mpt.tl st_hk_hint; node/state_disk3_hot.tl
// d3h_answer1, TL_D3H_CHECK=1 recomputes it), instead of one st_keccak256
// a read on L (10.3% of L's cycles at 10 GiB, ae0524e70's profile). A key
// whose read the store answers elsewhere drops its hint at the next take.
enum X3HkFlag {
    Unread,
    Off,
    On,
}
var x3_hkf: X3HkFlag;
var x3_hkk: [u8; 16] = "TL_X3_HKB=";
const X3_HKS = 96;                 // per position: round 1's key (0), round 2's (32), the candidate's (64)
var x3_hkb: [u8; 3145728];         // PR_MAXTX * X3_HKS
@total fn x3_hk_on() -> u64 {
    if x3_hkf == X3HkFlag.Unread {
        x3_hkf = X3HkFlag.Off;
        if xe_getenv(bufaddr(x3_hkk), 10) == 1 {
            x3_hkf = X3HkFlag.On;
        }
    }
    if x3_hkf == X3HkFlag.On {
        return 1;
    }
    return 0;
}

// Position j's trie key r (0, 32 or 64) in x3_hkb.
@span(return, 32) @pre(j < PR_MAXTX && r <= 64) fn x3_hkp(j: u64, r: u64) -> u64 {
    return mpt_sl(bufaddr(x3_hkb), 3145728, j * X3_HKS + r, 32);
}

// Hint the store with position j's trie key r for the 32-byte key k32.
@span(k32, 32) fn x3_hk_give(j: u64, r: u64, k32: u64) -> u64 {
    if x3_hkf != X3HkFlag.On || j >= PR_MAXTX || r > 64 {
        return 0;
    }
    return st_hk_hint(k32, x3_hkp(j, r));
}

// Round 1's trie keys (TL_X3_HKB): each position's slot key (X3_TFL 1) or
// seen key (2), and its candidate's seen key (X3_TCF 1), XE_KB at a time.
fn x3_hk_r1(nc: u64) -> u64 {
    let kb = 0;
    let j = 0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        let x = x3_tsp(j);
        let fl = load64(x + X3_TFL);
        if fl == 1 || fl == 2 {
            let src = x + X3_TRK;
            if fl == 2 {
                src = x + X3_TOK;
            }
            xe_kput(kb, src, 32, x3_hkp(j, 0));
            kb = kb + 1;
            if kb >= XE_KB {
                xe_kmany(XE_KB);
                kb = 0;
            }
        }
        let pc = x3_cand[j];
        if load64(x + X3_TCF) == 1 && pc < PR_MAXTX {
            xe_kput(kb, x3_rec(pc) + XR_SEEN, 32, x3_hkp(j, 64));
            kb = kb + 1;
            if kb >= XE_KB {
                xe_kmany(XE_KB);
                kb = 0;
            }
        }
        j = j + 1;
    }
    if kb <= XE_KB {
        xe_kmany(kb);
    }
    return 0;
}

// Round 2's (TL_X3_HKB): the seen keys of the hashes the slots read held
// (X3_TFL 3).
fn x3_hk_r2(nc: u64) -> u64 {
    let kb = 0;
    let j = 0;
    while j < nc && j < PR_MAXTX fuel PR_MAXTX {
        let x = x3_tsp(j);
        if load64(x + X3_TFL) == 3 {
            xe_kput(kb, x + X3_TOK, 32, x3_hkp(j, 32));
            kb = kb + 1;
            if kb >= XE_KB {
                xe_kmany(XE_KB);
                kb = 0;
            }
        }
        j = j + 1;
    }
    if kb <= XE_KB {
        xe_kmany(kb);
    }
    return 0;
}

fn x3_ring_need(nc: u64) -> u64 {
""")
rep("""    if pf == 1 {
        xn_pf_flush();
    }
    // round 1's reads:""","""    if pf == 1 {
        xn_pf_flush();
    }
    let hk = x3_hk_on();
    if hk == 1 {
        x3_hk_r1(nc);
    }
    // round 1's reads:""")
rep("""            if xn_ring_rd(ps, nm, x1 + X3_TRK, h1, x1 + X3_TOLD) == 0 {
                return XE_U64;
            }
            store64(hd1, xn_lrec);""","""            x3_hk_give(j1, 0, x1 + X3_TRK);
            if xn_ring_rd(ps, nm, x1 + X3_TRK, h1, x1 + X3_TOLD) == 0 {
                return XE_U64;
            }
            store64(hd1, xn_lrec);""")
rep("""        } else if f1 == 2 {
            if x3_nm_u64h(x1 + X3_TOK, x3_hdl(ps) + 8) == 0 {""","""        } else if f1 == 2 {
            x3_hk_give(j1, 0, x1 + X3_TOK);
            if x3_nm_u64h(x1 + X3_TOK, x3_hdl(ps) + 8) == 0 {""")
rep("""    if m2 <= XE_KB {
        xe_kmany(m2);
    }
    // round 2:""","""    if m2 <= XE_KB {
        xe_kmany(m2);
    }
    if hk == 1 && n2 > 0 {
        x3_hk_r2(nc);
    }
    // round 2:""")
rep("""                    let nz2 = x3_nm_u64h(x2 + X3_TOK, hs2 + 8);""","""                    x3_hk_give(j2, 32, x2 + X3_TOK);
                    let nz2 = x3_nm_u64h(x2 + X3_TOK, hs2 + 8);""")
rep("""            xn_seen_note(x3_rec(pc) + XR_SEEN);
            if xn_rd(nm, x3_rec(pc) + XR_SEEN, 0, v) == 0 {""","""            xn_seen_note(x3_rec(pc) + XR_SEEN);
            x3_hk_give(jc, 64, x3_rec(pc) + XR_SEEN);
            if xn_rd(nm, x3_rec(pc) + XR_SEEN, 0, v) == 0 {""")
open(p,'w').write(s)
