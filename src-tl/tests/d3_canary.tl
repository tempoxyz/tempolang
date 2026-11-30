// @test_only
// d3_canary.tl: the disk3 canaries, in place of
// node/state_disk3_canary_none.tl in tests/node/state_disk/build.sh's
// disk3 build (tests/node/state_disk3/run.sh). Never linked into a node:
// the first line marks it test-only, and the node builds refuse it
// (scripts/testonly.sh; docs/ARCHITECTURE.md, "Test-only code").
//   TL_D3_R3_CANARY=N  the N-th finalization from staging handed a root off
//                      by a bit (the store's own checks, a merge's or the
//                      next block's parent check, must catch it)
//   TL_D3_R3_PCAN=K    store/v3_r3p.tl's canaries (v3p_canary): 4 no layer
//                      streamed at r3's restart, 5 the first record's leaf
//                      count of a close off by one (a self-check merge must
//                      halt: V2_HALT + 26)
//   TL_V3_PF=9         the side table's rule not applied (entries of older
//                      views taken: store/v3_pf.tl v3p_pfcanary 5)
// and the sizes tests/node/state_disk3/wrap.sh makes small, which a node
// must never take from its environment:
//   TL_D3H_CAP0=N      the pre-T11 nonce ring wraps at N (at most 300,000;
//                      node/state_disk3_hot.tl D3H_CAP0)
//   TL_D3_EVK=K        only every K-th idle over budget evicts (several
//                      blocks' marks between two syncs of the nonce tables)
//   TL_D3S_BKR=N       r3's kept records ring N records long
//                      (node/state_disk3_r3.tl d3s_bkring)
@trusted("test-only canaries: raw byte flips in the records and roots the tests corrupt");

var d3t_k_cn: [u8; 16] = "TL_D3_R3_CANARY=";
var d3t_k_pc: [u8; 16] = "TL_D3_R3_PCAN=";
var d3t_k_c0: [u8; 16] = "TL_D3H_CAP0=";
var d3t_k_ev: [u8; 16] = "TL_D3_EVK=";
var d3t_k_br: [u8; 16] = "TL_D3S_BKR=";
var d3t_cn: u64;
var d3t_sv: [u8; 32];

fn d3t_env(n: u64) -> u64 {
    d3t_cn = d3s_env(bufaddr(d3t_k_cn), 16, n, 0);
    v3p_canary = d3s_env(bufaddr(d3t_k_pc), 14, n, 0);
    return 0;
}

fn d3t_sizes() -> u64 {
    d3h_cap0 = d3_env_num(bufaddr(d3t_k_c0), 12, D3H_CAP0, 1);
    d3_evk = d3_env_num(bufaddr(d3t_k_ev), 10, 0, 0);
    d3s_bkcap = wmul(d3_env_num(bufaddr(d3t_k_br), 11, 0, 0), D3S_BKE);
    return 0;
}

fn d3t_pf_side(on: u64) -> u64 {
    if on == 9 {
        v3p_pfcanary = 5;
    }
    return 0;
}

fn d3t_fin(n: u64, fr: u64) -> u64 {
    if d3t_cn != 0 && n == d3t_cn {
        store8(fr + 31, load8(fr + 31) ^ 1);
    }
    return 0;
}

fn d3t_nocatch() -> u64 {
    if v3p_canary == 4 {
        return 1;
    }
    return 0;
}

fn d3t_bk(off: Off, n: Len) -> u64 {
    if v3p_canary == 5 && n > 0 {
        let c = d3s_bkat(wadd(off, 124), 1);
        store8(c, load8(c) ^ 1);
    }
    return 0;
}

fn d3t_stx_bk(at: u64, got: u64) -> u64 {
    if v3p_canary == 5 && got > 0 {
        let c = bufaddr(d3t_sv);
        d3x_get_at(wadd(at, 124), c, 32, 0, 1);
        store8(c, load8(c) ^ 1);
        d3x_put_at(wadd(at, 124), c, 32, 0, 1);
    }
    return 0;
}
