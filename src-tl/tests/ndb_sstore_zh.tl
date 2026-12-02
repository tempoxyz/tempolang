// ndb_sstore_zh.tl: regression test for bk_state_sstore_zh / d3_slot_zh under
// TL_D3_NDB=1 after v3t eviction (xe x3_put_nonce seen[old_h] := 0 path).
//
//   ndb_sstore_zh STORE_PATH USE_ZH
//     USE_ZH=0: uses bk_state_sstore (reference)
//     USE_ZH=1: uses bk_state_sstore_zh(..., z=0) on evicted NonceManager slots
//
// Both runs must produce identical block state roots and end with all 100
// NonceManager seen slots zeroed.

enum IfRes {
    Ok,
    Unavailable,
    Invalid,
    NotPrecompile,
}
var if_nonce: u64;
var if_rec: u64;
var if_code: u64;
var if_shint: u64;
var if_code_len: u64;

var d_rng: u64;
var d_writes: u64;
var d_sum: u64;
const D_NADDR = 1;
const D_NGS = 1;
const D_ADDRB = 20;
const D_GSB = 52;
var d_addrs: u64;
var d_gs: u64;
@capacity(D_NGS, drop) var d_gsn: u64;

var zh_path: [u8; 4096];
var zh_nm: [u8; 20];
var zh_other: [u8; 20];
var zh_k: [u8; 32];
var zh_hk: [u8; 32];
var zh_v: [u8; 32];
var zh_z: [u8; 32];
var zh_r: [u8; 32];
var zh_d: [u8; 32];
var zh_par: [u8; 32];

fn zh_num(idx: u64, def: u64) -> u64 {
    if argc() <= idx {
        return def;
    }
    let n = sys_argv_raw(idx);
    let v = 0;
    let i = 0;
    while i < n && i < 20 fuel 20 {
        let c = sys_arg[i];
        if c < '0' || c > '9' {
            break;
        }
        v = wadd(wmul(v, 10), wsub(c, '0'));
        i = i + 1;
    }
    return v;
}

@span(p, 32) fn zh_u64(p: u64, hi: u64, lo: u64) -> u64 {
    pf_zero(p, 32);
    pf_w64(p, 32, 16, hi);
    pf_w64(p, 32, 24, lo);
    return 0;
}

fn zh_hex(b: u64) -> u64 {
    let hi = (b >> 4) & 15;
    let lo = b & 15;
    if hi < 10 { put('0' + hi); } else { put('a' + hi - 10); }
    if lo < 10 { put('0' + lo); } else { put('a' + lo - 10); }
    return 0;
}

fn zh_print_root(tag: u64, blk: u64) -> u64 {
    put(tag); put(' '); put_num(blk); put(' ');
    let i = 0;
    while i < 32 fuel 32 {
        zh_hex(zh_r[i]);
        i = i + 1;
    }
    put(10);
    return 0;
}

fn zh_begin_blk(blk: u64) -> u64 {
    if ovl_open(0) != IfRes.Ok {
        exit(18);
    }
    if state_begin_block(blk, bufaddr(zh_par)) != IfRes.Ok {
        exit(19);
    }
    return 0;
}

fn zh_commit_blk(blk: u64) -> u64 {
    if state_root(bufaddr(zh_r)) != IfRes.Ok {
        exit(21);
    }
    st_cp32(bufaddr(zh_d), bufaddr(zh_r));
    store64(bufaddr(zh_d), blk);
    if ovl_seal(bufaddr(zh_d)) != IfRes.Ok {
        exit(22);
    }
    if ovl_commit(bufaddr(zh_d)) != IfRes.Ok {
        exit(23);
    }
    st_cp32(bufaddr(zh_par), bufaddr(zh_r));
    return 0;
}

fn main() -> u64 {
    if argc() < 3 {
        exit(2);
    }
    d_addrs = rt_alloc(D_ADDRB);
    d_gs = rt_alloc(D_GSB);
    let pn = sys_argv_raw(1);
    let i = 0;
    while i < pn && i < 4000 fuel 4000 {
        zh_path[i] = sys_arg[i];
        i = i + 1;
    }
    zh_path[i] = 0;
    let use_zh = zh_num(2, 1);

    // NonceManager address: 0x4e4f4e4345 00..00
    pf_zero(bufaddr(zh_nm), 20);
    zh_nm[0] = 0x4e; zh_nm[1] = 0x4f; zh_nm[2] = 0x4e; zh_nm[3] = 0x43; zh_nm[4] = 0x45;
    pf_zero(bufaddr(zh_other), 20);
    zh_other[0] = 0x20; zh_other[1] = 0xc0; zh_other[19] = 0x99;
    pf_zero(bufaddr(zh_z), 32);

    prestate_reset();
    if prestate_load_file(bufaddr(zh_path)) != 0 {
        exit(3);
    }
    prestate_reset();
    if state_root(bufaddr(zh_r)) != IfRes.Ok {
        exit(4);
    }
    zh_print_root('G', 0);
    st_cp32(bufaddr(zh_par), bufaddr(zh_r));

    // Block 1: write 100 NonceManager slots (never in v2 under NDB).
    zh_begin_blk(1);
    let k = 0;
    while k < 100 fuel 128 {
        zh_u64(bufaddr(zh_k), 0x1111, wadd(k, 1));
        zh_u64(bufaddr(zh_v), 0, wadd(0x5000, k));
        if bk_state_sstore(bufaddr(zh_nm), bufaddr(zh_k), bufaddr(zh_v)) != IfRes.Ok {
            exit(11);
        }
        k = k + 1;
    }
    zh_commit_blk(1);
    zh_print_root('R', 1);

    // Blocks 2..9: write 12,000 slots on zh_other so TL_V3_RT_MIB=1 evicts NonceManager slots from v3t.
    let b = 2;
    while b <= 9 fuel 16 {
        zh_begin_blk(b);
        let j = 0;
        while j < 1500 fuel 2048 {
            let id = wadd(wmul(wsub(b, 2), 1500), j);
            zh_u64(bufaddr(zh_k), 0x2222, wadd(id, 1));
            zh_u64(bufaddr(zh_v), 0, wadd(1, id));
            if bk_state_sstore(bufaddr(zh_other), bufaddr(zh_k), bufaddr(zh_v)) != IfRes.Ok {
                exit(13);
            }
            j = j + 1;
        }
        zh_commit_blk(b);
        b = b + 1;
    }
    // Drain stager and evict so NonceManager slots are guaranteed absent from v3t.
    d3x_sync();
    let evicted = v3t_evict(v3t_own(D3Site.Evict), 0, 0);
    zh_u64(bufaddr(zh_k), 0x1111, 1);
    let still_in = 0;
    if v3t_sfind(bufaddr(zh_nm), bufaddr(zh_k)) != 0 {
        still_in = 1;
    }

    // Block 10: zero all 100 evicted NonceManager slots via bk_state_sstore_zh (z=0) or bk_state_sstore.
    zh_begin_blk(10);
    k = 0;
    while k < 100 fuel 128 {
        zh_u64(bufaddr(zh_k), 0x1111, wadd(k, 1));
        if use_zh == 1 {
            st_keccak256(bufaddr(zh_k), 32, bufaddr(zh_hk));
            if bk_state_sstore_zh(bufaddr(zh_nm), bufaddr(zh_k), bufaddr(zh_z), bufaddr(zh_hk), 0) != IfRes.Ok {
                exit(15);
            }
        } else {
            if bk_state_sstore(bufaddr(zh_nm), bufaddr(zh_k), bufaddr(zh_z)) != IfRes.Ok {
                exit(16);
            }
        }
        k = k + 1;
    }
    zh_commit_blk(10);
    zh_print_root('R', 10);
    d3x_sync();

    put('E'); put('V'); put(' '); put_num(evicted); put(' '); put_num(still_in);
    put(' '); put_num(ndb_nonzero()); put(10);
    flush();
    if still_in != 0 {
        exit(30);
    }
    return 0;
}
