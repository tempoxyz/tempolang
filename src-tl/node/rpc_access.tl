// eth_createAccessList for the follower's RPC (node/rpc.tl dispatches it),
// as reth's create_access_list_with (rpc-eth-api helpers/call.rs): the
// request is prepared as for eth_call (node/rpc_call.tl rc_prepare: the
// same gas limit, fee and value rules) and run once with exec/alist.tl's
// access-list inspector (evm2's AccessListInspector), seeded with the
// request's own list; the touched addresses and keys, sorted (addresses,
// then each address's keys), are the answer's accessList. A run that
// reverts or halts answers that list with its gasUsed and the error eth_call
// would give as "error"; otherwise the request runs again with the list as
// its access list and gasUsed is that run's (an error there is reported the
// same way). A request that cannot execute (nonce, fee, intrinsic gas) is
// the RPC error eth_call gives.
//
// Exclusions (addresses BALANCE / EXTCODE* / SELFDESTRUCT / CALL* do not
// add): the sender, the top-level frame's destination (the to or the
// created address) and the fork's built-in precompiles; Tempo's own
// precompiles (TIP-20 tokens, fee manager, ...) are not in that set, as
// tempo answers. SLOAD / SSTORE keys are kept for every address. The
// request's seeds are dropped for the sender, the destination and the
// precompiles (the inspector prunes them once, at the top-level frame). A
// 0x76 request excludes and prunes nothing: tempo runs its calls without
// the inspector's depth-0 frame hook, so its answers list the sender, the
// calls' destinations and precompiles like any other address.

var rn_createAccessList: [u8; 24] = "eth_createAccessList";
var rk_ra_al: [u8; 16] = "accessList";
var rk_ra_addr: [u8; 8] = "address";
var rk_ra_keys: [u8; 16] = "storageKeys";
var rk_ra_gas: [u8; 8] = "gasUsed";
var rk_ra_err: [u8; 8] = "error";
var rm_ra_big: [u8; 32] = "access list too large";

var ra_first: [u8; 32];      // the top-level destination
var ra_has_first: u64;
var ra_ai: u64;              // AL_AMAX u64: address indices, sorted
var ra_ki: u64;              // AL_KMAX u64: key indices, sorted by (address, key)

@total @span(a, n, b, n) @pre(n <= 32) fn ra_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 0;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 1;
}

// key j before key i: by owner address, then key bytes.
fn ra_key_lt(j: u64, i: u64) -> u64 {
    let c = ra_cmp(al_addr(al_key_acct(j)), al_addr(al_key_acct(i)), 20);
    if c != 1 {
        return c == 0;
    }
    return ra_cmp(al_key(j), al_key(i), 32) == 0;
}

// Shell sort of n u64 indices at v; kind 0 addresses, 1 keys.
fn ra_sort(v: u64, n: u64, kind: u64) -> u64 {
    let gap = n / 2;
    while gap > 0 fuel 64 {
        let i = gap;
        while i < n fuel 1048576 {
            let x = load64(v + 8 * i);
            let j = i;
            while j >= gap fuel 1048576 {
                let y = load64(v + 8 * (j - gap));
                let lt = 0;
                if kind == 0 {
                    lt = ra_cmp(al_addr(x), al_addr(y), 20) == 0;
                } else {
                    lt = ra_key_lt(x, y);
                }
                if lt == 0 {
                    break;
                }
                store64(v + 8 * j, y);
                j = j - gap;
            }
            store64(v + 8 * j, x);
            i = i + 1;
        }
        if gap == 2 {
            gap = 1;
        } else {
            gap = gap * 5 / 11;
        }
    }
    return 0;
}

fn ra_sorted() -> u64 {
    if ra_ai == 0 {
        ra_ai = mmap(8 * AL_AMAX);
        ra_ki = mmap(8 * AL_KMAX);
    }
    let i = 0;
    while i < al_an fuel AL_AMAX {
        store64(ra_ai + 8 * i, i);
        i = i + 1;
    }
    i = 0;
    while i < al_kn fuel AL_KMAX {
        store64(ra_ki + 8 * i, i);
        i = i + 1;
    }
    ra_sort(ra_ai, al_an, 0);
    ra_sort(ra_ki, al_kn, 1);
    return 0;
}

// The sorted list as the request's access list (rc_al_*) for the second run.
fn ra_to_request() -> u64 {
    if al_an > RC_ALMAX || al_kn > RC_AKMAX {
        return 1;
    }
    rc_al_n = 0;
    rc_ak_n = 0;
    let k = 0;
    let i = 0;
    while i < al_an fuel AL_AMAX {
        let a = load64(ra_ai + 8 * i);
        mem_copy(rc_al_a + 32 * i, al_addr(a), 20);
        rc_al_k0[i] = rc_ak_n;
        while k < al_kn && al_key_acct(load64(ra_ki + 8 * k)) == a fuel AL_KMAX {
            mem_copy(rc_ak + 32 * rc_ak_n, al_key(load64(ra_ki + 8 * k)), 32);
            rc_ak_n = rc_ak_n + 1;
            k = k + 1;
        }
        rc_al_kn[i] = rc_ak_n - rc_al_k0[i];
        i = i + 1;
    }
    rc_al_n = al_an;
    return 0;
}

fn ra_write(used: u64, err: u64) -> u64 {
    rj_obj();
    rj_key(rk_ra_al);
    rj_arr();
    let k = 0;
    let i = 0;
    while i < al_an fuel AL_AMAX {
        let a = load64(ra_ai + 8 * i);
        rj_obj();
        rj_key(rk_ra_addr); rj_hex(al_addr(a), 20);
        rj_key(rk_ra_keys);
        rj_arr();
        while k < al_kn && al_key_acct(load64(ra_ki + 8 * k)) == a fuel AL_KMAX {
            rj_hex(al_key(load64(ra_ki + 8 * k)), 32);
            k = k + 1;
        }
        rj_end_arr();
        rj_end_obj();
        i = i + 1;
    }
    rj_end_arr();
    rj_key(rk_ra_gas); rj_qty(used);
    if err == 1 {
        rj_key(rk_ra_err); rj_str(rc_msg, rc_mn);
    }
    rj_end_obj();
    return 0;
}

// Pruned seed: the sender, the destination or a precompile (none for 0x76).
@total @span(a20, 20) fn ra_pruned(a20: u64) -> u64 {
    if rc_aa == 1 {
        return 0;
    }
    if mem_eq(a20, bufaddr(rc_from), 20) == 1 {
        return 1;
    }
    if ra_has_first == 1 && mem_eq(a20, bufaddr(ra_first), 20) == 1 {
        return 1;
    }
    let x = al_xn;
    al_xn = 0;
    let p = al_excluded(a20);
    al_xn = x;
    return p;
}

// The error message of a failed run (k: RC_REVERT / RC_HALT) into rc_msg;
// eth_call's own error path builds it (the error it sets is not sent). A
// Tempo precompile error prints as tempo's to_string of it: the Debug form
// of the jsonrpsee ErrorObject (code 3, the message, the data).
var ra_m1: [u8; 48] = "ErrorObject { code: ServerError(3), message: ";
var ra_m2: [u8; 32] = ", data: Some(RawValue(";
var ra_m3: [u8; 8] = ")) }";
var ra_buf: u64;
fn ra_err_msg(k: u64, gl: u64) -> u64 {
    if k != RC_REVERT {
        rc_fail_halt(rc_halt, gl);
        return 0;
    }
    rc_fail_revert();
    if rc_rev_tempo == 0 {
        return 0;
    }
    if ra_buf == 0 {
        ra_buf = mmap(65536);
    }
    let n = rc_mn;
    if n > 32768 {
        n = 32768;
    }
    mem_copy(ra_buf, rc_msg, n);
    rc_m_reset();
    rc_m_lit(bufaddr(ra_m1));
    rc_m_b('"');
    let i = 0;
    while i < n fuel 32768 {
        let c = load8(ra_buf + i);
        if c == '"' || c == 92 {
            rc_m_b(92);
        }
        rc_m_b(c);
        i = i + 1;
    }
    rc_m_b('"');
    rc_m_lit(bufaddr(ra_m2));
    rc_m_b('"');
    rc_m_hex(rc_out, rc_on);
    rc_m_b('"');
    rc_m_lit(bufaddr(ra_m3));
    return 0;
}

fn rpc_create_access_list(o: u64, oe: u64) -> u64 {
    if rc_prepare(o, oe) != 0 {
        return 1;
    }
    let gl = rc_gl;
    al_reset();
    // the top-level destinations (a 0x76 request runs its calls, then to)
    state_account(bufaddr(rc_from), rc_bal, rc_ch);
    rc_create_addr(if_nonce);
    ra_has_first = 0;
    if rc_aa == 1 {
        al_pre = 0;
    } else {
        let d = rc_ka;
        if rc_has_to == 1 {
            d = rc_to;
        }
        al_exclude(bufaddr(rc_from));
        al_exclude(d);
        mem_copy(bufaddr(ra_first), d, 20);
        ra_has_first = 1;
    }
    rc_trace = 2;
    let k = rc_exec(gl);
    rc_trace = 0;
    if k == RC_INVALID {
        return rc_fail_invalid();
    }
    if k == RC_NA {
        return rpc_fail(1, 32603, rc_m_na, 40);
    }
    let used = rc_used;
    // the request's own list seeds the inspector
    let i = 0;
    while i < rc_al_n fuel RC_ALMAX {
        let a = rc_al_at(i);
        if ra_pruned(a) == 0 {
            al_add_addr(a);
            let j = 0;
            while j < rc_al_kn[i] fuel RC_AKMAX {
                al_add_key(a, rc_ak + 32 * (rc_al_k0[i] + j));
                j = j + 1;
            }
        }
        i = i + 1;
    }
    if al_full == 1 {
        return rpc_fail(1, 32000, rm_ra_big, 32);
    }
    ra_sorted();
    if k != RC_OK {
        ra_err_msg(k, gl);
        return ra_write(used, 1);
    }
    if ra_to_request() != 0 {
        return rpc_fail(1, 32000, rm_ra_big, 32);
    }
    let k2 = rc_exec(gl);
    if k2 == RC_INVALID {
        return rc_fail_invalid();
    }
    if k2 == RC_NA {
        return rpc_fail(1, 32603, rc_m_na, 40);
    }
    if k2 != RC_OK {
        ra_err_msg(k2, gl);
        return ra_write(rc_used, 1);
    }
    return ra_write(rc_used, 0);
}

fn m_create_access_list() -> u64 {
    if rpc_np < 1 {
        return rpc_inv();
    }
    if load8(rq_param(0, rpc_pl[0])) != '{' {
        return rpc_inv();
    }
    // a state override (node/rpc_override.tl); reth takes no block overrides here
    if rpc_np > 2 && ro_parse_state(rq_param(2, rpc_pl[2]), rpc_pl[2], rq_param(2, rpc_pl[2])) != 0 {
        return 1;
    }
    if rpc_head_state(1) != 0 {
        return 1;
    }
    return rpc_create_access_list(rq_param(0, rpc_pl[0]), rq_param(0, rpc_pl[0]) + rpc_pl[0]);
}
@legacy;
