// node pc_reg.tl: the AddressRegistry precompile 0xfdc0.. (TIP-1022, T3+)
// at the node level. Reference: tempoxyz/tempo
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

const RG_E_COLLISION = 0xd36e8de2;      // MasterIdCollision(address)
const RG_E_MASTER = 0x8a3563c0;         // InvalidMasterAddress()
const RG_E_POW = 0x981d64be;            // ProofOfWorkFailed()
const RG_E_UNREG = 0xda56842c;          // VirtualAddressUnregistered()

var rg_inited: u64;
var rg_b: u64;           // scratch words rg_b + 32k, k < 8
var rg_t: u64;           // MasterRegistered topic

@once fn rg_init() -> u64 {
    if rg_inited == 1 {
        return 0;
    }
    rg_inited = 1;
    rg_b = nd_alloc(32 * 8);
    rg_t = np_c32(0xb5c59136d5edcbb7, 0x8af73e696fa65a73, 0xa2856c847f832a8d, 0x7be05cff85629015);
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

// registerVirtualMaster(bytes32 salt) -> bytes4: the checked program's
// register_virtual_master (examples/precompiles/address_registry.tl,
// node/pc_lg_address_registry.tl, prefix tlg_address_registry). Its externs are this
// call's verdicts (rg_xv valid master, rg_xp proof of work, rg_xi the id
// from keccak(sender || salt) bytes 4..7); its cells are data[id]'s packed
// slot: registered[id] is master_address != 0 (a metered SLOAD, the master
// kept in rg_w(4) for MasterIdCollision), and the write of
// master_of[id][sender] stores sender there (registration is write-once, so
// registered[id] = true is that same slot).
var rg_xv: u64;
var rg_xp: u64;
var rg_xi: u64;
var rg_lerr: u64;
var rg_la: u64;           // 3 argument words

fn tlg_address_registry_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if s == tlg_address_registry_S_valid_master {
        return lr_set(d, rg_xv, 0, 0, 0);
    }
    if s == tlg_address_registry_S_pow_ok {
        return lr_set(d, rg_xp, 0, 0, 0);
    }
    if s == tlg_address_registry_S_master_id_of {
        return lr_set(d, rg_xi, 0, 0, 0);
    }
    lr_zero(d);
    if rg_lerr != NP_OK {
        return 0;
    }
    let id = rg_w(2);
    w_to_be(id, 0, k0);
    let m = rg_w(4);
    let r = np_reg_master(id + 28, m);
    if r != NP_OK {
        rg_lerr = r;
        return 0;
    }
    if s == tlg_address_registry_S_registered {
        if hd_iszero(m, 20) == 0 {
            lr_set(d, 1, 0, 0, 0);
        }
        return 0;
    }
    // master_of[id][a]: the master is a
    let a = rg_w(1);
    w_to_be(a, 0, k1);
    if hd_eq(m, a + 12, 20) {
        lr_set(d, 1, 0, 0, 0);
    }
    return 0;
}

fn tlg_address_registry_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if rg_lerr != NP_OK || s != tlg_address_registry_S_master_of {
        return 0;
    }
    let id = rg_w(2);
    w_to_be(id, 0, k0);
    let k = rg_w(0);
    hd_map(k, id + 28, 4, 0);
    let r = np_group_load(np_a_fdc0, k);
    if r != NP_OK {
        rg_lerr = r;
        return 0;
    }
    let sv = rg_w(1);
    w_to_be(sv, 0, k1);
    hd_zero(sv, 12);
    r = np_sstore(np_a_fdc0, k, sv);
    if r != NP_OK {
        rg_lerr = r;
    }
    return 0;
}

fn rg_register(caller20: u64, inp: u64, n: u64) -> u64 {
    if np_need(n, 1) == 0 {
        return np_rev_empty();
    }
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    rg_xv = 0;
    if hd_iszero(caller20, 20) == 0 && np_is_virtual(caller20) == 0 && np_is_tip20(caller20) == 0 {
        rg_xv = 1;
    }
    let p = rg_w(2);
    hd_copy(p, caller20, 20);
    hd_copy(p + 20, np_arg(inp, 0), 32);
    let h = rg_w(3);
    keccak256(p, 52, h);
    rg_xp = hd_iszero(h, 4);
    rg_xi = np_be(h + 4, 4);
    rg_lerr = NP_OK;
    if rg_la == 0 {
        rg_la = nd_alloc(32 * 3);
    }
    w_from_be(rg_la, caller20, 0, 20);
    w_from_be(rg_la + 32, np_arg(inp, 0), 0, 32);
    lr_set(rg_la + 64, rg_xi, 0, 0, 0);
    let e = tlg_address_registry_register_virtual_master(rg_la);
    if rg_lerr != NP_OK {
        return rg_lerr;
    }
    if e == tlg_address_registry_E_InvalidMasterAddress {
        return np_rev(RG_E_MASTER);
    }
    if e == tlg_address_registry_E_ProofOfWorkFailed {
        return np_rev(RG_E_POW);
    }
    if e == tlg_address_registry_E_MasterIdCollision {
        return np_rev_addr(RG_E_COLLISION, rg_w(4));
    }
    if e != 0 {
        // unreachable: the witness is the id this call computed, and the
        // checker proved the program faults nowhere
        return np_uns(162);
    }
    // MasterRegistered(bytes4 indexed masterId, address indexed masterAddress)
    let id = h + 4;
    let t = rg_w(5);
    hd_copy(t, rg_t, 32);
    hd_zero(t + 32, 64);
    hd_copy(t + 32, id, 4);
    hd_copy(t + 76, caller20, 20);
    r = np_emit(np_a_fdc0, 3, t, t, 0);
    if r != NP_OK {
        return r;
    }
    let npo2 = np_o();
    hd_zero(npo2, 32);
    hd_copy(npo2, id, 4);
    np_out_len = 32;
    return NP_OK;
}

fn np_registry2(caller20: u64, inp: u64, n: u64) -> u64 {
    rg_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_REG, inp, n) == 0 {
        return np_rev_empty();
    }
    if sel == 0x5c559d20 {
        return rg_register(caller20, inp, n);
    }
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
