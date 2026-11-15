// node dkg.tl: the T15 boundary DKG outcome check. Reference:
// tempoxyz/tempo crates/evm/src/block.rs check_boundary_outcome,
// crates/evm/src/common.rs dkg_ceremony_config and
// DkgCeremonyConfig::boundary_outcome, crates/dkg-onchain-artifacts
// (OnchainDkgOutcome), crates/precompiles/src/validator_config_v2
// (get_active_validators) and commonware 2026.10.0's codec, ordered::Set,
// feldman_desmedt::Output, Sharing, Poly, G2 and ed25519 PublicKey readers.
//
// API: dkg_boundary_check(number, epoch_len, extra, extra_len) -> 0 ok,
// 1 reject (dkg_reason says why), 2 unavailable (a state read answered
// IF_UNAVAILABLE, or a cap below was hit: dkg_cap). The caller checks the
// fork (T15) and calls it before the block's transactions, while
// state_sload still reads the parent state. It passes (0) when
// (number + 1) % epoch_len != 0, when ValidatorConfigV2 is not initialized
// in the parent state, or when it was initialized above number - 1 (those
// boundaries took their players from ValidatorConfig V1); dkg_ran says
// whether the outcome was decoded and compared.
//
// Otherwise the header extra data must decode strictly as OnchainDkgOutcome
// (no trailing bytes):
//   UInt<u64> epoch (canonical LEB128: no zero continuation byte, no bits
//     past 64)
//   Output<MinSig, ed25519>: summary (32 bytes); Sharing: mode byte (0, the
//     only mode ModeVersion v0 reads), total (u32 big-endian, 1..=65535),
//     poly (UInt<u32> count 1..=65535, then that many compressed G2 points,
//     96 bytes, each on the curve, not infinity and in G2); dealers and
//     players (sets, 1..=65535), revealed (set, 0..=65535)
//   next_players (set, 1..=65535)
//   is_next_full_dkg (one byte, 0 or 1)
// A set is a UInt<u32> length then 32-byte ed25519 keys, each decoding like
// curve25519-dalek's decompress (crypto/ed25519.tl ed_decode), in strictly
// increasing byte order. Then, as boundary_outcome builds the expected
// outcome: epoch == number / epoch_len + 1; next_players == the public keys
// of getActiveValidators whose ingress parses as a std SocketAddr, egress as
// a std IpAddr and key as ed25519, sorted and deduplicated;
// is_next_full_dkg == (next_network_identity_rotation_epoch == epoch).
//
// dkg_reason: 1 decode, 2 epoch, 3 next players, 4 full-DKG flag, 5 state
// (ValidatorConfigV2 storage that the Rust reads refuse: a Vec length or a
// full-slot u64 past its type, a short string length over 31, a long one
// over u32, invalid UTF-8, an active index of 0 or past 2^32). The Rust
// check returns those as block execution errors, so they reject too.
//
// ValidatorConfigV2 (0xcccccccc00..01) slots read here (layout as in
// pc_vc2.tl): 0 config (is_init byte 11, init_at_height bytes 3..10,
// big-endian byte indexes); 4 next_network_identity_rotation_epoch (full
// slot u64); 6 active_indices (Vec<u64>: length at 6, element i at
// keccak(6) + i / 4, big-endian byte offset 24 - 8 (i % 4), 1-indexed into
// validators); 1 validators (record i at keccak(1) + 6 i, not bounds
// checked, like the Rust's unchecked index: +0 public_key, +2 ingress,
// +3 egress, Solidity strings: short in the slot with length * 2 in byte
// 31, long as length * 2 + 1 with data at keccak(slot) + k). Only those
// slots are read (the Rust record read also loads +1, +4 and +5, whose
// values the check does not use).
//
// Needs: state_sload and IF_OK (node/iface.tl), keccak256, crypto/sha512.tl
// and crypto/ed25519.tl (ed_setup, ed_decode, point slot ED_PA), the
// BLS12-381 files (bls_init, curve_init, fp_zero_raw, fp_push_hex,
// g2_decompress, ct_g2_from_affine, g2_in_subgroup; fe slots 13280..13291
// are this file's), and arena_alloc.

const DKG_OK = 0;
const DKG_REJECT = 1;
const DKG_UNAVAILABLE = 2;
const DKG_R_DECODE = 1;
const DKG_R_EPOCH = 2;
const DKG_R_PLAYERS = 3;
const DKG_R_FULL = 4;
const DKG_R_STATE = 5;
const DKG_MAXP = 65535;          // MAX_VALIDATORS (u16::MAX)
const DKG_MAXV = 4096;           // active validators modelled (more: unavailable)
const DKG_STRCAP = 4096;         // longest endpoint string modelled (more: unavailable)
const DKG_FAIL = 18446744073709551615;
@slots(fe, 2) const DKG_RAW = 13280;           // fe slots: compressed G2 (2)
@slots(fe, 4) const DKG_AFF = 13282;           // affine G2 (4)
@slots(fe, 6) const DKG_PJ = 13286;            // projective G2 (6)

var dkg_reason: u64;
var dkg_ran: u64;        // 1: V2 was initialized at the parent, the outcome compared
var dkg_cap: u64;        // 1: unavailable because a cap was hit, not a state read
// The decoded outcome (offsets into the extra data).
var dkg_epoch: u64;
var dkg_ep_len: u64;     // bytes of the epoch varint
var dkg_np: u64;         // next players
var dkg_np_cnt_at: u64;  // offset of their count
var dkg_np_at: u64;      // offset of their first key
var dkg_full: u64;
var dkg_full_at: u64;
// The expected outcome.
var dkg_exp_n: u64;      // next players (keys at dkg_keys)
var dkg_exp_full: u64;
var dkg_next_full: u64;  // next_network_identity_rotation_epoch
var dkg_active: u64;     // getActiveValidators length

var dkg_inited: u64;
var dkg_a: u64;          // 0xcccccccc00..01
var dkg_b: u64;          // scratch words dkg_b + 32 k, k < 16
var dkg_vbase: u64;      // keccak(pad(1))
var dkg_ibase: u64;      // keccak(pad(6))
var dkg_keys: u64;       // expected keys, 32 bytes each
var dkg_pk: u64;         // a record's public key
var dkg_in: u64;         // its ingress
var dkg_inl: u64;
var dkg_eg: u64;         // its egress
var dkg_egl: u64;
var dkg_sl: u64;         // dkg_load_str: length
var dkg_n: u64;          // dkg_num: the number read
var dkg_gn: u64;         // dkg_groups: groups read
var dkg_g4: u64;         // dkg_groups: ended with an embedded IPv4
var dkg_buf: u64;        // decoder: extra data
var dkg_cp: u64;         // decoder: position
var dkg_ce: u64;         // decoder: end
var dkg_cerr: u64;       // decoder: 1 after an error
var dkg_set_at: u64;     // dkg_set: offset of the first key

@once fn dkg_init() -> u64 {
    if dkg_inited == 1 {
        return 0;
    }
    dkg_inited = 1;
    dkg_a = arena_alloc(32);
    store8(dkg_a, 204);
    store8(dkg_a + 1, 204);
    store8(dkg_a + 2, 204);
    store8(dkg_a + 3, 204);
    store8(dkg_a + 19, 1);
    dkg_b = arena_alloc(32 * 16);
    dkg_vbase = arena_alloc(32);
    dkg_ibase = arena_alloc(32);
    dkg_u64_32(dkg_w(0), 1);
    keccak256(dkg_w(0), 32, dkg_vbase);
    dkg_u64_32(dkg_w(0), 6);
    keccak256(dkg_w(0), 32, dkg_ibase);
    dkg_keys = arena_alloc(32 * DKG_MAXV + 32);
    dkg_pk = arena_alloc(32);
    dkg_in = arena_alloc(DKG_STRCAP + 32);
    dkg_eg = arena_alloc(DKG_STRCAP + 32);
    bls_init();
    curve_init();
    ed_setup();
    return 0;
}

@total @pre(k <= 6) fn dkg_w(k: u64) -> u64 {
    return dkg_b + 32 * k;
}

// ---- words ---------------------------------------------------------------

fn dkg_u64_32(out32: u64, v: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out32 + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 8 fuel 8 {
        store8(out32 + 31 - i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// out32 = base32 + k (mod 2^256), big-endian; out32 may be base32.
fn dkg_add(out32: u64, base32: u64, k: u64) -> u64 {
    let c = k;
    let i = 0;
    while i < 32 fuel 32 {
        let s = load8(base32 + 31 - i) + (c & 255);
        store8(out32 + 31 - i, s & 255);
        c = (c >> 8) + (s >> 8);
        i = i + 1;
    }
    return 0;
}

@total @span(p, n) @pre(n <= 8) fn dkg_be(p: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

@total @span(p, n) @pre(n <= 32) fn dkg_zero(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(d, n, s, n) @pre(n <= 16777216) fn dkg_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16777216 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

// Byte order of two 32-byte keys: 0 a < b, 1 equal, 2 a > b.
@total @span(a, 32, b, 32) fn dkg_cmp(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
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

// ---- state ---------------------------------------------------------------

// ValidatorConfigV2 slot s32 into out32: 0, or DKG_UNAVAILABLE.
fn dkg_sload(s32: u64, out32: u64) -> u64 {
    if state_sload(dkg_a, s32, out32) != IF_OK {
        return DKG_UNAVAILABLE;
    }
    return 0;
}

// std's String::from_utf8: 1 when p[0..l] is valid UTF-8.
fn dkg_utf8(p: u64, l: u64) -> u64 {
    let i = 0;
    while i < l fuel 16777216 {
        let c = load8(p + i);
        if c < 128 {
            i = i + 1;
            continue;
        }
        let n = 0;
        let v = 0;
        let lo = 0;
        if c >= 194 && c <= 223 {
            n = 1;
            v = c & 31;
            lo = 128;
        } else if c >= 224 && c <= 239 {
            n = 2;
            v = c & 15;
            lo = 2048;
        } else if c >= 240 && c <= 244 {
            n = 3;
            v = c & 7;
            lo = 65536;
        } else {
            return 0;
        }
        if i + n >= l {
            return 0;
        }
        let k = 1;
        while k <= n fuel 3 {
            let d = load8(p + i + k);
            if (d & 192) != 128 {
                return 0;
            }
            v = (v << 6) | (d & 63);
            k = k + 1;
        }
        if v < lo || v > 1114111 {
            return 0;
        }
        if v >= 55296 && v <= 57343 {
            return 0;
        }
        i = i + n + 1;
    }
    return 1;
}

// The Solidity string at slot s32 into dst (dkg_sl its length): 0,
// DKG_REJECT (a state error, dkg_reason set) or DKG_UNAVAILABLE.
fn dkg_load_str(s32: u64, dst: u64) -> u64 {
    let v = dkg_w(4);
    let r = dkg_sload(s32, v);
    if r != 0 {
        return r;
    }
    let b31 = load8(v + 31);
    let l = 0;
    if (b31 & 1) == 0 {
        l = b31 / 2;
        if l > 31 {
            dkg_reason = DKG_R_STATE;
            return DKG_REJECT;
        }
        dkg_copy(dst, v, l);
    } else {
        // (value - 1) / 2 must fit a u32.
        if dkg_zero(v, 24) == 0 {
            dkg_reason = DKG_R_STATE;
            return DKG_REJECT;
        }
        l = dkg_be(v + 24, 8) >> 1;
        if l > 4294967295 {
            dkg_reason = DKG_R_STATE;
            return DKG_REJECT;
        }
        if l > DKG_STRCAP {
            dkg_cap = 1;
            return DKG_UNAVAILABLE;
        }
        let ds = dkg_w(5);
        let ck = dkg_w(6);
        keccak256(s32, 32, ds);
        let i = 0;
        while i * 32 < l fuel 129 {
            dkg_add(ck, ds, i);
            r = dkg_sload(ck, v);
            if r != 0 {
                return r;
            }
            let c = l - i * 32;
            if c > 32 {
                c = 32;
            }
            dkg_copy(dst + i * 32, v, c);
            i = i + 1;
        }
    }
    if dkg_utf8(dst, l) == 0 {
        dkg_reason = DKG_R_STATE;
        return DKG_REJECT;
    }
    dkg_sl = l;
    return 0;
}

// ---- std::net parsing (core::net::parser) ----------------------------------

@total fn dkg_digit(c: u64, radix: u64) -> u64 {
    if c >= 48 && c <= 57 {
        return c - 48;
    }
    if radix == 16 {
        if c >= 97 && c <= 102 {
            return c - 87;
        }
        if c >= 65 && c <= 70 {
            return c - 55;
        }
    }
    return 255;
}

// read_number(radix, max_digits (0: none), allow_zero_prefix) into a type
// whose largest value is maxv, at p[i..l]: the index past it (dkg_n the
// value), or DKG_FAIL. It takes every digit there is: a digit past
// max_digits or an overflow fails the whole number.
fn dkg_num(p: u64, i: u64, l: u64, radix: u64, maxd: u64, zero_ok: u64, maxv: u64) -> u64 {
    let st = i;
    let v = 0;
    while i < l fuel 16777216 {
        let d = dkg_digit(load8(p + i), radix);
        if d >= radix {
            break;
        }
        v = v * radix + d;
        if v > maxv {
            return DKG_FAIL;
        }
        i = i + 1;
        if maxd != 0 && i - st > maxd {
            return DKG_FAIL;
        }
    }
    if i == st {
        return DKG_FAIL;
    }
    if zero_ok == 0 && load8(p + st) == 48 && i - st > 1 {
        return DKG_FAIL;
    }
    dkg_n = v;
    return i;
}

// read_ipv4_addr at p[i..l]: four decimal octets (at most three digits, no
// leading zero), dot separated.
@span(p, l) fn dkg_v4(p: u64, i: u64, l: u64) -> u64 {
    let g = 0;
    while g < 4 fuel 4 {
        if g > 0 {
            if i >= l {
                return DKG_FAIL;
            }
            if load8(p + i) != 46 {
                return DKG_FAIL;
            }
            i = i + 1;
        }
        i = dkg_num(p, i, l, 10, 3, 0, 255);
        if i == DKG_FAIL {
            return DKG_FAIL;
        }
        g = g + 1;
    }
    return i;
}

// read_ipv6_addr's read_groups at p[i..l] with room for limit groups: the
// index past them, dkg_gn groups read, dkg_g4 = 1 when an embedded IPv4
// (two groups, tried while at least two are left) ended them.
@span(p, l) @pre(limit <= 8) fn dkg_groups(p: u64, i: u64, l: u64, limit: u64) -> u64 {
    dkg_g4 = 0;
    let n = 0;
    while n < limit fuel 8 {
        let j = i;
        let sep = 1;
        if n > 0 {
            sep = 0;
            if j < l {
                if load8(p + j) == 58 {
                    sep = 1;
                    j = j + 1;
                }
            }
        }
        if sep == 0 {
            dkg_gn = n;
            return i;
        }
        if n + 1 < limit {
            let k = dkg_v4(p, j, l);
            if k != DKG_FAIL {
                dkg_gn = n + 2;
                dkg_g4 = 1;
                return k;
            }
        }
        let h = dkg_num(p, j, l, 16, 4, 1, 65535);
        if h == DKG_FAIL {
            dkg_gn = n;
            return i;
        }
        i = h;
        n = n + 1;
    }
    dkg_gn = n;
    return i;
}

fn dkg_v6(p: u64, i: u64, l: u64) -> u64 {
    i = dkg_groups(p, i, l, 8);
    let head = dkg_gn;
    if head == 8 {
        return i;
    }
    if dkg_g4 == 1 {
        return DKG_FAIL;
    }
    if i + 2 > l {
        return DKG_FAIL;
    }
    if load8(p + i) != 58 || load8(p + i + 1) != 58 {
        return DKG_FAIL;
    }
    return dkg_groups(p, i + 2, l, 7 - head);
}

// IpAddr::from_str: 1 when p[0..l] is an IPv4 or IPv6 address.
fn dkg_ip_ok(p: u64, l: u64) -> u64 {
    let k = dkg_v4(p, 0, l);
    if k != DKG_FAIL {
        return k == l;
    }
    k = dkg_v6(p, 0, l);
    if k == DKG_FAIL {
        return 0;
    }
    return k == l;
}

// ':' then a u16 port (any number of digits, leading zeros allowed).
@span(p, l) fn dkg_port(p: u64, i: u64, l: u64) -> u64 {
    if i >= l {
        return DKG_FAIL;
    }
    if load8(p + i) != 58 {
        return DKG_FAIL;
    }
    return dkg_num(p, i + 1, l, 10, 0, 1, 65535);
}

// SocketAddr::from_str: 1 when p[0..l] is <ipv4>:<port> or
// [<ipv6>[%<u32 scope id>]]:<port>.
@span(p, l) fn dkg_sock_ok(p: u64, l: u64) -> u64 {
    let k = dkg_v4(p, 0, l);
    if k != DKG_FAIL {
        k = dkg_port(p, k, l);
        if k != DKG_FAIL {
            return k == l;
        }
    }
    if l == 0 {
        return 0;
    }
    if load8(p) != 91 {
        return 0;
    }
    k = dkg_v6(p, 1, l);
    if k == DKG_FAIL {
        return 0;
    }
    if k < l {
        if load8(p + k) == 37 {
            let s = dkg_num(p, k + 1, l, 10, 0, 1, 4294967295);
            if s != DKG_FAIL {
                k = s;
            }
        }
    }
    if k >= l {
        return 0;
    }
    if load8(p + k) != 93 {
        return 0;
    }
    k = dkg_port(p, k + 1, l);
    if k == DKG_FAIL {
        return 0;
    }
    return k == l;
}

// ---- the parent's ValidatorConfigV2 ----------------------------------------

// dkg_ceremony_config(number) and boundary_outcome's player filter: 0 with
// dkg_keys / dkg_exp_n (sorted, deduplicated) and dkg_next_full; 3 when V2
// is not initialized as of number - 1; DKG_REJECT (state) or
// DKG_UNAVAILABLE.
fn dkg_config(number: u64) -> u64 {
    let s = dkg_w(0);
    let v = dkg_w(1);
    dkg_u64_32(s, 0);
    let r = dkg_sload(s, v);
    if r != 0 {
        return r;
    }
    if load8(v + 11) == 0 {
        return 3;
    }
    let parent = 0;
    if number > 0 {
        parent = number - 1;
    }
    if dkg_be(v + 3, 8) > parent {
        return 3;
    }
    // getActiveValidators: active_indices, then each record.
    dkg_u64_32(s, 6);
    r = dkg_sload(s, v);
    if r != 0 {
        return r;
    }
    if dkg_zero(v, 28) == 0 {
        dkg_reason = DKG_R_STATE;
        return DKG_REJECT;
    }
    let cnt = dkg_be(v + 24, 8);
    if cnt > DKG_MAXV {
        dkg_cap = 1;
        return DKG_UNAVAILABLE;
    }
    dkg_active = cnt;
    dkg_exp_n = 0;
    let b = dkg_w(2);
    let i = 0;
    while i < cnt fuel DKG_MAXV {
        dkg_add(s, dkg_ibase, i / 4);
        r = dkg_sload(s, v);
        if r != 0 {
            return r;
        }
        let idx1 = dkg_be(v + 24 - 8 * (i % 4), 8);
        if idx1 == 0 || idx1 > 4294967296 {
            dkg_reason = DKG_R_STATE;
            return DKG_REJECT;
        }
        dkg_add(b, dkg_vbase, 6 * (idx1 - 1));
        r = dkg_sload(b, dkg_pk);
        if r != 0 {
            return r;
        }
        dkg_add(s, b, 2);
        r = dkg_load_str(s, dkg_in);
        if r != 0 {
            return r;
        }
        dkg_inl = dkg_sl;
        dkg_add(s, b, 3);
        r = dkg_load_str(s, dkg_eg);
        if r != 0 {
            return r;
        }
        dkg_egl = dkg_sl;
        if dkg_sock_ok(dkg_in, dkg_inl) == 1 && dkg_ip_ok(dkg_eg, dkg_egl) == 1 {
            if ed_decode(ED_PA, dkg_pk) == 1 {
                dkg_copy(dkg_keys + 32 * dkg_exp_n, dkg_pk, 32);
                dkg_exp_n = dkg_exp_n + 1;
            }
        }
        i = i + 1;
    }
    // next_network_identity_rotation_epoch: a u64 in a full slot.
    dkg_u64_32(s, 4);
    r = dkg_sload(s, v);
    if r != 0 {
        return r;
    }
    if dkg_zero(v, 24) == 0 {
        dkg_reason = DKG_R_STATE;
        return DKG_REJECT;
    }
    dkg_next_full = dkg_be(v + 24, 8);
    dkg_sort();
    return 0;
}

// ordered::Set::from_iter_dedup over dkg_keys[0..dkg_exp_n].
fn dkg_sort() -> u64 {
    let t = dkg_w(3);
    let i = 1;
    while i < dkg_exp_n fuel DKG_MAXV {
        dkg_copy(t, dkg_keys + 32 * i, 32);
        let j = i;
        while j > 0 fuel DKG_MAXV {
            if dkg_cmp(dkg_keys + 32 * (j - 1), t) != 2 {
                break;
            }
            dkg_copy(dkg_keys + 32 * j, dkg_keys + 32 * (j - 1), 32);
            j = j - 1;
        }
        dkg_copy(dkg_keys + 32 * j, t, 32);
        i = i + 1;
    }
    let n = 0;
    i = 0;
    while i < dkg_exp_n fuel DKG_MAXV {
        let keep = 1;
        if n > 0 {
            if dkg_cmp(dkg_keys + 32 * (n - 1), dkg_keys + 32 * i) == 1 {
                keep = 0;
            }
        }
        if keep == 1 {
            if n != i {
                dkg_copy(dkg_keys + 32 * n, dkg_keys + 32 * i, 32);
            }
            n = n + 1;
        }
        i = i + 1;
    }
    dkg_exp_n = n;
    return 0;
}

// ---- OnchainDkgOutcome decoding ---------------------------------------------

@total fn dkg_bitlen(b: u64) -> u64 {
    let n = 0;
    while n < 8 && b > 0 fuel 8 {
        b = b >> 1;
        n = n + 1;
    }
    return n;
}

// commonware UInt<u{bits}> (canonical LEB128) at dkg_cp.
fn dkg_uint(bits: u64) -> u64 {
    let v = 0;
    let sh = 0;
    while 1 fuel 10 {
        if dkg_cp >= dkg_ce {
            dkg_cerr = 1;
            return 0;
        }
        let b = load8(dkg_buf + dkg_cp);
        dkg_cp = dkg_cp + 1;
        if sh > 0 && b == 0 {
            dkg_cerr = 1;
            return 0;
        }
        if bits - sh <= 7 {
            if dkg_bitlen(b) > bits - sh {
                dkg_cerr = 1;
                return 0;
            }
        }
        v = v | ((b & 127) << sh);
        if (b & 128) == 0 {
            return v;
        }
        sh = sh + 7;
    }
    dkg_cerr = 1;
    return 0;
}

// Raw fe slot d from the 48 big-endian bytes at a.
@slots(fe, d)
fn dkg_rawload(d: u64, a: u64) -> u64 {
    fp_zero_raw(d);
    let i = 0;
    while i < 48 fuel 48 {
        let b = load8(a + i);
        fp_push_hex(d, b >> 4);
        fp_push_hex(d, b & 15);
        i = i + 1;
    }
    return 0;
}

// G2::read: 1 when the 96 bytes at a are a compressed point of G2 other
// than infinity (blst_p2_uncompress, then is_inf and in_g2).
fn dkg_g2(a: u64) -> u64 {
    dkg_rawload(DKG_RAW, a);
    dkg_rawload(DKG_RAW + 1, a + 48);
    if g2_decompress(DKG_AFF, DKG_RAW) != 1 {
        return 0;
    }
    ct_g2_from_affine(DKG_PJ, DKG_AFF);
    return g2_in_subgroup(DKG_PJ);
}

// ordered::Set<ed25519::PublicKey> with a length in minlen..=65535: its
// length (first key at dkg_set_at).
fn dkg_set(minlen: u64) -> u64 {
    let n = dkg_uint(32);
    if dkg_cerr != 0 {
        return 0;
    }
    if n < minlen || n > DKG_MAXP {
        dkg_cerr = 1;
        return 0;
    }
    if dkg_ce - dkg_cp < 32 * n {
        dkg_cerr = 1;
        return 0;
    }
    dkg_set_at = dkg_cp;
    let i = 0;
    while i < n fuel 65535 {
        let k = dkg_buf + dkg_cp + 32 * i;
        if ed_decode(ED_PA, k) == 0 {
            dkg_cerr = 1;
            return 0;
        }
        if i > 0 {
            if dkg_cmp(k - 32, k) != 0 {
                dkg_cerr = 1;
                return 0;
            }
        }
        i = i + 1;
    }
    dkg_cp = dkg_cp + 32 * n;
    return n;
}

// OnchainDkgOutcome::decode of extra[0..len]: 0, or 1 on any error.
fn dkg_decode(extra: u64, len: u64) -> u64 {
    dkg_init();
    dkg_buf = extra;
    dkg_cp = 0;
    dkg_ce = len;
    dkg_cerr = 0;
    dkg_epoch = 0;
    dkg_np = 0;
    dkg_full = 0;
    let e = dkg_uint(64);
    if dkg_cerr != 0 {
        return 1;
    }
    dkg_epoch = e;
    dkg_ep_len = dkg_cp;
    // Output: summary, then the Sharing (mode, total, poly).
    if dkg_ce - dkg_cp < 32 + 1 + 4 {
        return 1;
    }
    dkg_cp = dkg_cp + 32;
    if load8(dkg_buf + dkg_cp) != 0 {
        return 1;
    }
    dkg_cp = dkg_cp + 1;
    let total = dkg_be(dkg_buf + dkg_cp, 4);
    if total == 0 || total > DKG_MAXP {
        return 1;
    }
    dkg_cp = dkg_cp + 4;
    let c = dkg_uint(32);
    if dkg_cerr != 0 {
        return 1;
    }
    if c == 0 || c > DKG_MAXP {
        return 1;
    }
    if dkg_ce - dkg_cp < 96 * c {
        return 1;
    }
    let j = 0;
    while j < c fuel 65535 {
        if dkg_g2(dkg_buf + dkg_cp) == 0 {
            return 1;
        }
        dkg_cp = dkg_cp + 96;
        j = j + 1;
    }
    // dealers, players, revealed
    dkg_set(1);
    if dkg_cerr != 0 {
        return 1;
    }
    dkg_set(1);
    if dkg_cerr != 0 {
        return 1;
    }
    dkg_set(0);
    if dkg_cerr != 0 {
        return 1;
    }
    dkg_np_cnt_at = dkg_cp;
    let np = dkg_set(1);
    if dkg_cerr != 0 {
        return 1;
    }
    dkg_np = np;
    dkg_np_at = dkg_set_at;
    if dkg_cp >= dkg_ce {
        return 1;
    }
    let f = load8(dkg_buf + dkg_cp);
    if f > 1 {
        return 1;
    }
    dkg_full = f;
    dkg_full_at = dkg_cp;
    dkg_cp = dkg_cp + 1;
    if dkg_cp != dkg_ce {
        return 1;
    }
    return 0;
}

// ---- the check -------------------------------------------------------------

fn dkg_boundary_check(number: u64, epoch_len: u64, extra: u64, extra_len: u64) -> u64 {
    dkg_init();
    dkg_reason = 0;
    dkg_ran = 0;
    dkg_cap = 0;
    dkg_epoch = 0;
    dkg_np = 0;
    dkg_full = 0;
    dkg_exp_n = 0;
    dkg_exp_full = 0;
    dkg_active = 0;
    if epoch_len == 0 {
        return DKG_OK;
    }
    let nx = number;
    if number < DKG_FAIL {
        nx = number + 1;
    }
    if nx % epoch_len != 0 {
        return DKG_OK;
    }
    let r = dkg_config(number);
    if r == 3 {
        return DKG_OK;
    }
    if r != 0 {
        return r;
    }
    dkg_ran = 1;
    if dkg_decode(extra, extra_len) != 0 {
        dkg_reason = DKG_R_DECODE;
        return DKG_REJECT;
    }
    let next = number / epoch_len + 1;
    dkg_exp_full = dkg_next_full == next;
    if dkg_epoch != next {
        dkg_reason = DKG_R_EPOCH;
        return DKG_REJECT;
    }
    if dkg_np != dkg_exp_n {
        dkg_reason = DKG_R_PLAYERS;
        return DKG_REJECT;
    }
    let i = 0;
    while i < dkg_np fuel 65535 {
        if dkg_cmp(extra + dkg_np_at + 32 * i, dkg_keys + 32 * i) != 1 {
            dkg_reason = DKG_R_PLAYERS;
            return DKG_REJECT;
        }
        i = i + 1;
    }
    if dkg_full != dkg_exp_full {
        dkg_reason = DKG_R_FULL;
        return DKG_REJECT;
    }
    return DKG_OK;
}
@legacy;
