// The next players and the network identity rotation epoch a boundary
// block's outcome reads from Tempo's validator config V2 precompile
// (0xcccccccc00000000000000000000000000000001, tempo crates/precompiles
// validator_config_v2) at the boundary's parent (tl0). Build after
// consensus/epoch.tl and crypto/keccak.tl; the includer defines
// vc_sload(slot32, out32) (the 32-byte storage word of that contract at
// the parent's state, zero when unset). Names vc_.
//
// Storage layout (the #[contract] struct, one field after another):
//   slot 1  validators: Vec<ValidatorRecord>, records of 6 slots at
//           keccak(1) + 6 i (public key first)
//   slot 4  next_network_identity_rotation_epoch (u64)
//   slot 6  active_indices: Vec<u64> of 1-based record indices, four per
//           slot from the low end at keccak(6) + k / 4
// The next players (parent_state next_players: get_active_validators'
// keys) are the active records' public keys as a sorted set;
// is_next_full_dkg is rotation epoch == next epoch.
//
//   vc_players(out)     the set encoding (UInt n, sorted keys) at out; n,
//                       0 when the contract lists none (or more than
//                       EP_MAXSET)
//   vc_rotation()       the rotation epoch

var vc_buf: u64;

fn vc_init() -> u64 {
    if vc_buf == 0 {
        vc_buf = arena_alloc(256);
    }
    return 0;
}

// slot32 = keccak(pad32(base)) + add (256-bit big-endian).
fn vc_dyn(base: u64, add: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(vc_buf + i, 0);
        i = i + 1;
    }
    store8(vc_buf + 31, base);
    keccak256(vc_buf, 32, out);
    let c = add;
    i = 32;
    while i > 0 fuel 32 {
        i = i - 1;
        let v = load8(out + i) + (c & 255);
        store8(out + i, v & 255);
        c = (c >> 8) + (v >> 8);
    }
    return 0;
}

fn vc_small(slot: u64, out: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, 0);
        i = i + 1;
    }
    store8(out + 31, slot);
    return 0;
}

// The low 8 bytes (big-endian word at w, from byte 24 - 8 k) as a u64.
fn vc_u64(w: u64, k: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(w + 24 - 8 * k + i);
        i = i + 1;
    }
    return v;
}

fn vc_rotation() -> u64 {
    vc_init();
    vc_small(4, vc_buf + 64);
    vc_sload(vc_buf + 64, vc_buf + 96);
    return vc_u64(vc_buf + 96, 0);
}

fn vc_players(out: u64) -> u64 {
    vc_init();
    vc_small(6, vc_buf + 64);
    vc_sload(vc_buf + 64, vc_buf + 96);
    let n = vc_u64(vc_buf + 96, 0);
    if n == 0 || n > EP_MAXSET {
        return 0;
    }
    let m = 0;
    let k = 0;
    while k < n fuel EP_MAXSET {
        vc_dyn(6, k / 4, vc_buf + 64);
        vc_sload(vc_buf + 64, vc_buf + 96);
        let idx = vc_u64(vc_buf + 96, k % 4);
        if idx > 0 {
            vc_dyn(1, 6 * (idx - 1), vc_buf + 64);
            vc_sload(vc_buf + 64, vc_buf + 128);
            // insert sorted, dropping duplicates
            let pos = 0;
            let dup = 0;
            while pos < m fuel EP_MAXSET {
                let c = ep_cmp(out + 1 + 32 * pos, vc_buf + 128, 32);
                if c == 1 {
                    dup = 1;
                    break;
                }
                if c == 2 {
                    break;
                }
                pos = pos + 1;
            }
            if dup == 0 {
                let j = m;
                while j > pos fuel EP_MAXSET {
                    ep_cpy(out + 1 + 32 * j, out + 1 + 32 * (j - 1), 32);
                    j = j - 1;
                }
                ep_cpy(out + 1 + 32 * pos, vc_buf + 128, 32);
                m = m + 1;
            }
        }
        k = k + 1;
    }
    store8(out, m);
    return m;
}
