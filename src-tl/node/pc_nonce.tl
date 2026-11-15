// node pc_nonce.tl: the Nonce precompile 0x4e4f4e4345 00.. (NonceManager) as
// a callable contract at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/nonce/{mod.rs,dispatch.rs},
// crates/contracts/src/precompiles/nonce.rs (INonce).
//
// The only selector is the view getNonce(address account, uint256 nonceKey)
// (all forks): key 0 is the protocol nonce, kept in the account, and reverts
// ProtocolNonceNotSupported(); any other key reads nonces[account][key].
// The 2D nonce increments and the expiring-nonce ring are written by the
// transaction handler (node/handler.tl hd_nonce_slot), not through calls.
//
// Storage: nonces 0 (mapping address -> mapping uint256 -> uint64, the u64
// right-aligned in its word), expiring_nonce_seen 1, expiring_nonce_ring 2,
// expiring_nonce_ring_ptr 3.

const NC_E_PROTOCOL = 0x1bc81ca9;   // ProtocolNonceNotSupported()

var nc_a: u64;           // 0x4e4f4e4345 00.. (20 bytes, 32 allocated)
var nc_b: u64;           // 4 scratch words

@once fn nc_init() -> u64 {
    if nc_a != 0 {
        return 0;
    }
    nc_a = arena_alloc(32);
    hd_zero(nc_a, 32);
    store8(nc_a, 0x4e);
    store8(nc_a + 1, 0x4f);
    store8(nc_a + 2, 0x4e);
    store8(nc_a + 3, 0x43);
    store8(nc_a + 4, 0x45);
    nc_b = arena_alloc(32 * 4);
    return 0;
}

// 1 when a20 is the Nonce precompile address.
fn np_is_nonce(a20: u64) -> u64 {
    nc_init();
    return hd_eq(a20, nc_a, 20);
}

fn np_nonce(caller20: u64, inp: u64, n: u64) -> u64 {
    nc_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_nosel();                   // a halt before T1
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_NONCE, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel != 0x89535803 {
        return np_unknown_sel(sel);
    }
    // getNonce(address account, uint256 nonceKey)
    if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 {
        return np_rev_empty();
    }
    let key = np_arg(inp, 1);
    if hd_iszero(key, 32) {
        return np_rev(NC_E_PROTOCOL);
    }
    let s0 = nc_b;
    hd_map(s0, np_arg_addr(inp, 0), 20, 0);
    let s1 = nc_b + 32;
    hd_map2(s1, key, 32, s0);
    let v = nc_b + 64;
    r = np_sload(nc_a, s1, v);
    if r != NP_OK {
        return r;
    }
    return np_ret64(np_be(v + 24, 8));
}
@legacy;
