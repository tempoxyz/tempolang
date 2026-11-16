// node pc_reg.tl: the AddressRegistry precompile 0xfdc0.. (TIP-1022, T3+)
// at the node level: its views and the registration's host externs. The
// call (tlg_address_registry_abi) and registerVirtualMaster are generated
// by gen0 from examples/precompiles/address_registry.tl into
// node/pc_lg_address_registry.tl; selectors it does not declare come here
// (np_registry_views). Reference: tempoxyz/tempo
// crates/precompiles/src/address_registry/{mod.rs,dispatch.rs},
// crates/primitives/src/address.rs (TempoAddressExt).
//
// Layout (#[contract] AddressRegistry): data 0, Mapping<MasterId (bytes4,
// left-padded key), RegistryData>; RegistryData is one packed slot:
// master_address bytes 12..31 | reserved bytes4 1..11 | ty byte 0 (written
// zero; before T4 the store loads the slot first).
//
// A virtual address carries 0xfd x 10 in bytes 4..13, its masterId in bytes
// 0..3 and its user tag in bytes 14..19. registerVirtualMaster needs
// keccak(sender || salt) to start with four zero bytes (masterId = bytes
// 4..7) and a valid master (not zero, virtual or a TIP-20 address).

const RG_E_UNREG = 0xda56842c;          // VirtualAddressUnregistered()

var rg_inited: u64;
var rg_b: u64;           // scratch words rg_b + 32k, k < 8

@once fn rg_init() -> u64 {
    if rg_inited == 1 {
        return 0;
    }
    rg_inited = 1;
    rg_b = nd_alloc(32 * 8);
    return 0;
}

@trusted("word k of rg_b, its init: nd_alloc(32 * 8); k <= 5; before the init rg_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 5) fn rg_w(k: u64) -> u64 {
    return rg_b + 32 * k;
}

// get_master(id4): the registered master into out20 (zero when none).
fn np_reg_master(id4: u64, out20: u64) -> u64 {
    rg_init();
    let k = rg_w(0);
    let v = rg_w(1);
    hd_map(k, id4, 4, 0);
    let r = np_sload(np_a_fdc0, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(out20, v + 12, 20);
    return NP_OK;
}

// The registration's externs, computed on the host from its arguments at a
// (sender, salt): valid_master is TempoAddressExt::is_valid_master (not
// zero, virtual or a TIP-20 address); pow_ok and master_id_of are the
// registration hash keccak256(sender || salt): its first 4 bytes zero, and
// its bytes 4..7.
var rg_hb: [u8; 96];

fn tlg_address_registry_host_register_virtual_master(a: u64) -> u64 {
    let p = bufaddr(rg_hb);
    w_to_be(p, 0, a);
    w_to_be(p, 32, a + 32);
    let v = 1;
    if hd_iszero(p + 12, 20) || np_is_virtual(p + 12) || np_is_tip20(p + 12) {
        v = 0;
    }
    tlg_address_registry_in_valid_master = v;
    keccak256(p + 12, 52, p + 64);
    tlg_address_registry_in_pow_ok = hd_iszero(p + 64, 4);
    tlg_address_registry_in_master_id_of = np_be(p + 68, 4);
    return NP_OK;
}

// The views: selector sel of the call inp[0..n], after the generated
// call's input gas and ABI checks.
fn np_registry_views(caller20: u64, inp: u64, n: u64, sel: u64) -> u64 {
    rg_init();
    let r = NP_OK;
    if sel == 0xd84ab166 {
        // getMaster(bytes4)
        // bytes4: its first 4 bytes; the zero tail is checked from T11
        if np_need(n, 1) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0) + 4, 28) == 0) {
            return np_rev_empty();
        }
        let m = rg_w(4);
        r = np_reg_master(np_arg(inp, 0), m);
        if r != NP_OK {
            return r;
        }
        return np_ret_addr(m);
    }
    if sel == 0xa8da6aa7 && gas_tempo < Fork.T5 {
        return np_unknown_sel(sel);
    }
    if sel == 0xfbea9d67 || sel == 0xe2fc56ef || sel == 0xd501235a || sel == 0xb35d6fb9 || sel == 0xa8da6aa7 {
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let a = np_arg_addr(inp, 0);
        let virt = np_is_virtual(a);
        if sel == 0xd501235a {
            // isVirtualAddress(address)
            return np_ret64(virt);
        }
        if sel == 0xa8da6aa7 {
            // isImplicitlyApproved(address): fee manager, DEX, channel reserve
            let hi = np_be(a, 4);
            let ok = hd_iszero(a + 4, 16) && (hi == 0xfeec0000 || hi == 0xdec00000 || hi == 0x4d505000);
            return np_ret64(ok);
        }
        if sel == 0xb35d6fb9 {
            // decodeVirtualAddress(address) -> (bool, bytes4, bytes6)
            hd_zero(np_o(), 96);
            if virt {
                let npo1 = np_o();
                store8(npo1 + 31, 1);
                hd_copy(npo1 + 32, a, 4);
                hd_copy(npo1 + 64, a + 14, 6);
            }
            np_out_len = 96;
            return NP_OK;
        }
        if sel == 0xfbea9d67 && gas_tempo < Fork.T3 {
            return np_ret_addr(a);
        }
        if virt == 0 {
            if sel == 0xfbea9d67 {
                return np_ret_addr(a);
            }
            hd_zero(np_o(), 32);
            np_out_len = 32;
            return NP_OK;
        }
        let m = rg_w(4);
        r = np_reg_master(a, m);
        if r != NP_OK {
            return r;
        }
        if sel == 0xfbea9d67 && hd_iszero(m, 20) {
            return np_rev(RG_E_UNREG);
        }
        return np_ret_addr(m);
    }
    return np_unknown_sel(sel);
}
@legacy;
