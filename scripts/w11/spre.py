
def rep(p,a,b,c=1):
    s=open(p).read(); assert s.count(a)==c,(p,s.count(a),a[:70]); open(p,'w').write(s.replace(a,b))
hot='src-tl/node/state_disk3_hot.tl'
rep(hot,"""var d3h_sv: u64;                    // 1: d3h_sraw is seen[the ring slot just answered]'s slot
""","""var d3h_sv: u64;                    // 1: d3h_sraw is seen[the ring slot just answered]'s slot; 2 (TL_D3H_SPRE) d3h_sh is its hash, the slot not yet hashed
// TL_D3H_SPRE (xe_nst_d3.tl xn_sp_on): after a ring answer the seen slot of
// its hash is not hashed at once (d3h_sslot); the hash waits in d3h_sh
// (d3h_sv 2), and the next read takes x3's hint that it is that seen slot
// (d3h_sp_hint: x3_ring_need's round 2 hashed seen keys in its
// keccak256_many batch), else hashes it then. TL_D3H_CHECK=1 hashes every
// hinted one and halts (75) on a difference.
var d3h_sh: [u8; 32];
var d3h_spv: u64;                   // 1: d3h_sps is keccak(d3h_sph . 1), x3's hint for the next read
var d3h_sps: [u8; 32];
var d3h_sph: [u8; 32];
var d3h_n_spt: u64;                 // seen slots matched by a hint, without a keccak
var d3h_n_spl: u64;                 // waiting seen slots hashed at a later read (no hint for it)
""")
rep(hot,"""    if d3h_sv == 1 && v3t_eq32(slot32, 32, 0, bufaddr(d3h_sraw), 32, 0) == 1 {
        v3t_z32(out32, 32, 0);
        d3h_ha = wadd(d3h_ha, 1);
        return 2;
    }
""","""    if d3h_sv == 2 {
        if d3h_sp_take(slot32) == 1 {
            v3t_z32(out32, 32, 0);
            d3h_ha = wadd(d3h_ha, 1);
            return 2;
        }
        d3h_sslot(bufaddr(d3h_sh), bufaddr(d3h_sraw));
        d3h_sv = 1;
        d3h_n_spl = wadd(d3h_n_spl, 1);
    }
    if d3h_sv == 1 && v3t_eq32(slot32, 32, 0, bufaddr(d3h_sraw), 32, 0) == 1 {
        v3t_z32(out32, 32, 0);
        d3h_ha = wadd(d3h_ha, 1);
        return 2;
    }
""")
rep(hot,"""    d3h_sv = 0;
    if v3t_zero(h) == 0 {
        d3h_sslot(h, bufaddr(d3h_sraw));
        d3h_sv = 1;
    }""","""    d3h_sv = 0;
    d3h_spv = 0;
    if v3t_zero(h) == 0 {
        if xn_sp_on() == 1 {
            v3t_cp32(bufaddr(d3h_sh), 32, 0, h, 32, 0);
            d3h_sv = 2;
        } else {
            d3h_sslot(h, bufaddr(d3h_sraw));
            d3h_sv = 1;
        }
    }""")
rep(hot,"""// d3h_answer's: 0 not answered, else the path (1 seen, 2 absent seen, 3 ring).""","""// x3's hint (TL_D3H_SPRE): slot32 is keccak(h32 . 1), seen[h32]'s slot,
// hashed in x3_ring_need's batch; for the next read only.
@span(slot32, 32, h32, 32) fn d3h_sp_hint(slot32: u64, h32: u64) -> u64 {
    v3t_cp32(bufaddr(d3h_sps), 32, 0, slot32, 32, 0);
    v3t_cp32(bufaddr(d3h_sph), 32, 0, h32, 32, 0);
    d3h_spv = 1;
    return 0;
}

// 1 when the hint names slot32 as the seen slot of the hash waiting in
// d3h_sh (d3h_sv 2), else 0; the hint is gone either way. Check mode
// hashes it and halts (75) when it differs.
var d3h_mspre: [u8; 48] = "state_disk3: hinted seen slot differs";
@span(slot32, 32) fn d3h_sp_take(slot32: u64) -> u64 {
    if d3h_spv == 0 {
        return 0;
    }
    d3h_spv = 0;
    if v3t_eq32(slot32, 32, 0, bufaddr(d3h_sps), 32, 0) == 0 || v3t_eq32(bufaddr(d3h_sph), 32, 0, bufaddr(d3h_sh), 32, 0) == 0 {
        return 0;
    }
    if d3h_check != 0 {
        let x = bufaddr(d3h_cmp);
        d3h_sslot(bufaddr(d3h_sh), x);
        d3h_same(x, slot32, bufaddr(d3h_mspre), 0);
    }
    d3h_n_spt = wadd(d3h_n_spt, 1);
    return 1;
}

// d3h_answer's: 0 not answered, else the path (1 seen, 2 absent seen, 3 ring).""")
nd='src-tl/xe/xe_nst_d3.tl'
rep(nd,"""// the hints the state took (a record-table miss it answered without a keccak)""","""// TL_D3H_SPRE=1: x3 tells disk3's nonce tables that the seen read it is
// about to make is seen[h]'s (its round 2 hashed the slot in a batch), so
// the answer after a ring answer needs no keccak (state_disk3_hot.tl
// d3h_sp_hint, d3h_sp_take). Default 0 until its box A/B wins.
var xn_sp_k: [u8; 16] = "TL_D3H_SPRE=";
var xn_spv: XnHk;
fn xn_sp_on() -> u64 {
    if xn_spv == XnHk.Unread {
        xn_spv = XnHk.Off;
        if imp_env(bufaddr(xn_sp_k), 12, 0) == 1 {
            xn_spv = XnHk.On;
        }
    }
    if xn_spv == XnHk.On {
        return 1;
    }
    return 0;
}
@span(k32, 32, h32, 32) fn xn_sp_hint(k32: u64, h32: u64) -> u64 {
    return d3h_sp_hint(k32, h32);
}
// seen slots matched by a hint, and waiting ones hashed at a later read
@total fn xn_sp_taken() -> u64 {
    return d3h_n_spt;
}
@total fn xn_sp_late() -> u64 {
    return d3h_n_spl;
}

// the hints the state took (a record-table miss it answered without a keccak)""")
nm='src-tl/xe/xe_nst.tl'
rep(nm,"""@total fn xn_hk_taken() -> u64 {
    return 0;
}
""","""@total fn xn_hk_taken() -> u64 {
    return 0;
}
// TL_D3H_SPRE's seen-slot hints (xe_nst_d3.tl): none in memory.
@total fn xn_sp_on() -> u64 {
    return 0;
}
@total @span(k32, 32, h32, 32) fn xn_sp_hint(k32: u64, h32: u64) -> u64 {
    return 0;
}
@total fn xn_sp_taken() -> u64 {
    return 0;
}
@total fn xn_sp_late() -> u64 {
    return 0;
}
""")
x3='src-tl/xe/xe_x3.tl'
rep(x3,"""                    if hk == 1 {
                        xn_hk_hint(x2 + X3_TOK, x3_hkrp(j2));
                    }
                    let nz2 = x3_nm_u64h(x2 + X3_TOK, hs2 + 8);""","""                    if hk == 1 {
                        xn_hk_hint(x2 + X3_TOK, x3_hkrp(j2));
                    }
                    if sp == 1 {
                        xn_sp_hint(x2 + X3_TOK, rs2);   // X3_TOK is keccak(rs2 . HD_SEEN)
                    }
                    let nz2 = x3_nm_u64h(x2 + X3_TOK, hs2 + 8);""")
rep(x3,"""    let hk = xn_hk_on();
    if hk == 1 {
        x3_hk_r1(nc);
    }""","""    let hk = xn_hk_on();
    if hk == 1 {
        x3_hk_r1(nc);
    }
    let sp = xn_sp_on();""")
rep(x3,"x3_keep x3_hk x3_hkt \";","x3_keep x3_hk x3_hkt x3_sp x3_spl \";")
rep(x3,"""    x3_kv(38, xn_hk_taken());
""","""    x3_kv(38, xn_hk_taken());
    x3_kv(39, xn_sp_taken());
    x3_kv(40, xn_sp_late());
""",2)
