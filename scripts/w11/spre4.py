
def rep(p,a,b,c=1):
    s=open(p).read(); assert s.count(a)==c,(p,s.count(a),a[:70]); open(p,'w').write(s.replace(a,b))
hot='src-tl/node/state_disk3_hot.tl'
rep(hot,"""    if d3h_sv == 2 {
        if d3h_sp_take(slot32) == 1 {
            v3t_z32(out32, 32, 0);
            d3h_ha = wadd(d3h_ha, 1);
            return 2;
        }
        d3h_sslot(bufaddr(d3h_sh), bufaddr(d3h_sraw));
        d3h_sv = 1;
        d3h_n_spl = wadd(d3h_n_spl, 1);
    }""","""    if d3h_sv == 2 {
        let sp = d3h_sp_take(slot32);
        if sp == 1 {
            v3t_z32(out32, 32, 0);
            d3h_ha = wadd(d3h_ha, 1);
            return 2;
        }
        // a ring read (hd_ringh offered) or a seen read hinted for another
        // hash is not seen[h]: the hash keeps waiting, unhashed
        if sp == 0 && hd_ringh == 0 {
            d3h_sslot(bufaddr(d3h_sh), bufaddr(d3h_sraw));
            d3h_sv = 1;
            d3h_n_spl = wadd(d3h_n_spl, 1);
        }
    }""")
rep(hot,"""// 1 when the hint names slot32 as the seen slot of the hash waiting in
// d3h_sh (d3h_sv 2), else 0; the hint is gone either way. Check mode
// hashes it and halts (75) when it differs.""","""// x3's hint for slot32 against the hash waiting in d3h_sh (d3h_sv 2):
// 1 the hint names slot32 as seen[that hash]; 2 it names slot32 as the
// seen slot of another hash, so slot32 is not seen[that hash]; 0 no hint
// for slot32. The hint is gone either way. Check mode hashes a hinted
// slot (1 or 2) and halts (75) when it differs.""")
rep(hot,"""    if v3t_eq32(slot32, 32, 0, bufaddr(d3h_sps), 32, 0) == 0 || v3t_eq32(bufaddr(d3h_sph), 32, 0, bufaddr(d3h_sh), 32, 0) == 0 {
        return 0;
    }
    if d3h_check != 0 {
        let x = bufaddr(d3h_cmp);
        d3h_sslot(bufaddr(d3h_sh), x);
        d3h_same(x, slot32, bufaddr(d3h_mspre), 0);
    }
    d3h_n_spt = wadd(d3h_n_spt, 1);
    return 1;""","""    if v3t_eq32(slot32, 32, 0, bufaddr(d3h_sps), 32, 0) == 0 {
        return 0;
    }
    if d3h_check != 0 {
        let x = bufaddr(d3h_cmp);
        d3h_sslot(bufaddr(d3h_sph), x);
        d3h_same(x, slot32, bufaddr(d3h_mspre), 0);
    }
    if v3t_eq32(bufaddr(d3h_sph), 32, 0, bufaddr(d3h_sh), 32, 0) == 0 {
        d3h_n_spo = wadd(d3h_n_spo, 1);
        return 2;
    }
    d3h_n_spt = wadd(d3h_n_spt, 1);
    return 1;""")
rep(hot,"var d3h_n_spl: u64;                 // waiting seen slots hashed at a later read (no hint for it)\n","var d3h_n_spl: u64;                 // waiting seen slots hashed at a later read (no hint for it)\nvar d3h_n_spo: u64;                 // seen reads hinted for another hash (the waiting one kept unhashed)\n")
x3='src-tl/xe/xe_x3.tl'
rep(x3,"""        } else if f1 == 2 {
            if hk == 1 {
                xn_hk_hint(x1 + X3_TOK, x3_hkrp(j1));
            }""","""        } else if f1 == 2 {
            if hk == 1 {
                xn_hk_hint(x1 + X3_TOK, x3_hkrp(j1));
            }
            if sp == 1 {
                xn_sp_hint(x1 + X3_TOK, rs1);   // X3_TOK is keccak(rs1 . HD_SEEN)
            }""")
rep(x3,"""            if xn_hk_on() == 1 {
                xn_hk_hint(x3_rec(pc) + XR_SEEN, x3_hkcp(jc));
            }""","""            if xn_hk_on() == 1 {
                xn_hk_hint(x3_rec(pc) + XR_SEEN, x3_hkcp(jc));
            }
            if xn_sp_on() == 1 {
                xn_sp_hint(x3_rec(pc) + XR_SEEN, x3_rec(pc) + XR_REPLAY);   // XR_SEEN is keccak(XR_REPLAY . HD_SEEN)
            }""")
