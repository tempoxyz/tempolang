// node pc_committee.tl: the CurrentCommittee precompile 0xc077e0.. (TIP-1070,
// T8+) at the node level. Reference: tempoxyz/tempo
// crates/precompiles/src/current_committee/{mod.rs,dispatch.rs} and
// crates/evm/src/block.rs apply_current_committee_system_call.
//
// Layout (#[contract] CurrentCommittee): epoch 0 (u64), ids 1 (Vec<B256>:
// length at 1, key i at keccak(1) + i).
//
// setCommitteeMembers is system-only (caller zero): from T8 the block
// executor calls it after the transactions of every block whose number + 1
// is a multiple of the epoch length, with the epoch and the players of the
// DKG outcome in the header's extra data. System writes are free and move
// no TIP-1060 storage credits; np_committee_set is that write for the
// block-level hook (unmetered), the dispatch answers EVM callers.

const CC_E_UNAUTH = 0x82b42900;         // Unauthorized()
// Past this many keys getCommitteeMembers' reads (2100 gas each, or 1900
// each in an access list) cost over 137M gas, past the 30M transaction cap.
const CC_MAXK = 65536;

var cc_inited: u64;
var cc_a: u64;           // 0xc077e000..
var cc_b: u64;           // scratch words cc_b + 32k, k < 8

@once fn cc_init() -> u64 {
    if cc_inited == 1 {
        return 0;
    }
    cc_inited = 1;
    cc_a = np_c20(0xc077e000);
    cc_b = nd_alloc(32 * 8);
    return 0;
}

@trusted("word k of cc_b, its init: nd_alloc(32 * 8); k <= 7; before the init cc_b is 0 and the word is below 64 KiB, so a use faults") @span(return, 32) @pre(k <= 7) fn cc_w(k: u64) -> u64 {
    return cc_b + 32 * k;
}

// Unmetered storage write of v32 at k32 (the system call's).
fn cc_raw_store(k32: u64, v32: u64) -> u64 {
    let e = hd_ent(cc_a, k32);
    let w = np_tw(48);
    w_from_be(w, v32, 0, 32);
    if w_eq(sx_ent(e) + 40, w) == 0 {
        sx_sto_write(e, w);
    }
    return 0;
}

fn cc_raw_load(k32: u64, out32: u64) -> u64 {
    let e = hd_ent(cc_a, k32);
    w_to_be(out32, 0, sx_ent(e) + 40);
    return 0;
}

// set_committee_members(epoch, keys[0..n] (32 bytes each)) as the system
// call writes it: epoch, then the Vec (T5+: the stale tail cleared first,
// then the length and the keys).
fn np_committee_set(epoch: u64, keys: u64, n: u64) -> u64 {
    cc_init();
    let k = cc_w(0);
    let v = cc_w(1);
    let d = cc_w(2);
    let s = cc_w(3);
    np_u64_32(k, 0);
    np_u64_32(v, epoch);
    cc_raw_store(k, v);
    np_u64_32(k, 1);
    keccak256(k, 32, d);
    if tz_tempo >= Fork.T5 {
        cc_raw_load(k, v);
        let prev = np_be(v + 24, 8);
        if hd_iszero(v, 24) && prev > n {
            hd_zero(v, 32);
            let i = n;
            while i < prev fuel 16777216 {
                vc_slot(s, d, i);
                cc_raw_store(s, v);
                i = i + 1;
            }
        }
    }
    np_u64_32(v, n);
    cc_raw_store(k, v);
    let j = 0;
    while j < n fuel 16777216 {
        vc_slot(s, d, j);
        cc_raw_store(s, keys + 32 * j);
        j = j + 1;
    }
    return 0;
}

fn np_committee(caller20: u64, inp: u64, n: u64) -> u64 {
    cc_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        return np_rev_empty();
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_COMMITTEE, inp, n) == 0 {
        return np_rev_empty();
    }
    let k = cc_w(4);
    let v = cc_w(5);
    if sel == 0xb2a275f9 {
        // getCommitteeMembers() -> (uint64 epoch, bytes32[] publicKeys)
        np_u64_32(k, 0);
        r = np_sload(cc_a, k, v);
        if r != NP_OK {
            return r;
        }
        let epoch = np_be(v + 24, 8);
        np_u64_32(k, 1);
        r = np_sload(cc_a, k, v);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(v, 28) == 0 {
            return vc_panic(0x11);              // load_checked_len past u32
        }
        let cnt = np_be(v + 24, 8);
        if cnt > CC_MAXK {
            return NP_OOG;
        }
        let npo1 = np_o();
        np_u64_32(npo1, epoch);
        np_u64_32(npo1 + 32, 64);
        np_u64_32(npo1 + 64, cnt);
        let d = cc_w(6);
        let s = cc_w(7);
        keccak256(k, 32, d);
        let i = 0;
        while i < cnt fuel CC_MAXK {
            vc_slot(s, d, i);
            r = np_sload(cc_a, s, np_o() + 96 + 32 * i);
            if r != NP_OK {
                return r;
            }
            i = i + 1;
        }
        np_out_len = 96 + 32 * cnt;
        return NP_OK;
    }
    if sel == 0x229bdd9c {
        // setCommitteeMembers(uint64, bytes32[]): system-only. The whole
        // call decodes before the static check and the caller check: the
        // array's offset and length words must fit usize, and the length
        // word and every element must lie inside the calldata. Before T11
        // the epoch is its word's low 8 bytes (unused: only the system call
        // gets past the caller check); from T11 np_abi_ok has already
        // checked canonical offsets, padding and trailing bytes.
        if np_need(n, 2) == 0 || (gas_tempo >= Fork.T11 && hd_iszero(np_arg(inp, 0), 24) == 0) || hd_iszero(np_arg(inp, 1), 24) == 0 {
            return np_rev_empty();
        }
        let off = np_be(np_arg(inp, 1) + 24, 8);
        if off > n - 4 || n - 4 - off < 32 {
            return np_rev_empty();
        }
        let lp = inp + 4 + off;
        if hd_iszero(lp, 24) == 0 || np_be(lp + 24, 8) > (n - 4 - off - 32) / 32 {
            return np_rev_empty();
        }
        r = np_mut();
        if r != NP_OK {
            return r;
        }
        if hd_iszero(caller20, 20) == 0 {
            return np_rev(CC_E_UNAUTH);
        }
        // Unreachable: only the block-end system call has caller zero, and
        // np_committee_set applies it; no transaction frame has that caller.
        return np_uns(153);
    }
    return np_unknown_sel(sel);
}
@legacy;
