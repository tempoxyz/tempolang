// node pc_zone.tl: ZoneFactory 0x5af2.. (TIP-1091, T10+) mutators at the
// node level; the views (owner, nextZoneId, zones, isZonePortal) are
// pc_sys.tl's np_zone_factory. Reference: tempoxyz/tempo
// crates/precompiles/src/zone_factory/{mod.rs,dispatch.rs,portal.rs}.
//
// Layout (#[contract] ZoneFactory): slot 0 next_zone_id u32 bytes 28..31 |
// owner bytes 8..27; zones 1 (Mapping<u32, ZoneInfoStorage>).
//
// transferOwnership(newOwner): owner read, NotOwner unless the caller,
// then the owner field written (read-modify-write of slot 0) and
// OwnershipTransferred(previousOwner, newOwner). createZone: below.

const ZF_E_NOT_OWNER = 0x30cd7471;      // NotOwner()

var zf_b: u64;
var zf_t_own: u64;       // OwnershipTransferred(address,address)

fn zf_init() -> u64 {
    if zf_b != 0 {
        return 0;
    }
    zf_b = arena_alloc(32 * 8);
    zf_t_own = np_c32(0x8be0079c53165914, 0x1344cd1fd0a4f284, 0x19497f9722a3daaf, 0xe3b4186f6b6457e0);
    return 0;
}

fn np_zone_factory2(caller20: u64, inp: u64, n: u64) -> u64 {
    if n < 4 {
        return np_zone_factory(caller20, inp, n);
    }
    let sel = np_be(inp, 4);
    if sel == 0x89677d9e {
        let r = np_use(np_input_cost(n));
        if r != NP_OK {
            return r;
        }
        if np_abi_ok(PA_ZF, inp, n) == 0 {
            return np_rev_empty();
        }
        return zc_create(caller20, inp, n);
    }
    if sel != 0xf2fde38b {
        return np_zone_factory(caller20, inp, n);
    }
    zf_init();
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    // transferOwnership(address)
    if np_abi_ok(PA_ZF, inp, n) == 0 {
        return np_rev_empty();
    }
    if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
        return np_rev_empty();
    }
    r = np_mut();
    if r != NP_OK {
        return r;
    }
    let a = np_zf_a();
    let k = zf_b;
    let v = zf_b + 32;
    np_u64_32(k, 0);
    r = np_sload(a, k, v);
    if r != NP_OK {
        return r;
    }
    if hd_eq(v + 8, caller20, 20) == 0 {
        return np_rev(ZF_E_NOT_OWNER);
    }
    let t = zf_b + 64;
    hd_copy(t, zf_t_own, 32);
    hd_zero(t + 32, 12);
    hd_copy(t + 44, v + 8, 20);
    hd_zero(t + 64, 12);
    hd_copy(t + 76, np_arg_addr(inp, 0), 20);
    r = np_sload(a, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v + 8, np_arg_addr(inp, 0), 20);
    r = np_sstore(a, k, v);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return np_emit(a, 3, t, t, 0);
}

// ---- createZone (zone_factory/mod.rs create_zone, portal.rs initialize) ----
//
// Calldata: createZone(CreateZoneParams): the tuple at its offset, head
// initialToken, accessMode, gatewayMode, allowedAccounts (offset),
// zoneGateways (offset), admin, sequencers (offset), threshold, rpcUrl
// (offset), offsets relative to the tuple.
//
// The portal at 0x5ad0 || 0 x 4 || zone_id (u64 be) gets the ERC-1167 proxy
// runtime (code deposit gas) and the ZonePortal Solidity layout:
//   0 admin, 6 token_configs (enabled byte 31 | deposits_active byte 30),
//   7 enabled_tokens (address[]), 12 rpc_url, 15 zone_id bytes 28..31 |
//   messenger bytes 8..27, 16 verifier bytes 12..31 | initialized byte 11 |
//   sequencer_set_version bytes 3..10 | sequencer_threshold byte 2,
//   18 sequencers (address[]), 20 role (Mapping<address, uint8>: Sequencer
//   1, Account 2, CallbackGateway 3), 21 is_access_enforced byte 31 |
//   is_gateway_enforced byte 30, 23 leader bytes 12..31 | leader_epoch
//   bytes 4..11, 24 leader_activation_tempo_block bytes 24..31 |
//   token_enable_count_block bytes 0..7, 25 tokens_enabled_in_current_block
//   bytes 24..31, 26 token_enablement_hash, 28 token_enablement_cursor_
//   initialized byte 23 (T13+).
// Each field is written on its own (shared slots read-modify-write; T5+
// dynamic writes read the old length / head first). The factory's
// zones[zone_id] record: +0 zone_id bytes 28..31 | portal bytes 8..27 |
// access byte 7 | gateway byte 6, +1 admin, +2 sequencers, +3 threshold
// byte 31 | verifier bytes 11..30, +4 rpc_url.

const ZF_E_TOKEN = 0xc1ab6dc1;          // InvalidToken()
const ZF_E_POLICY = 0x8074d401;         // TokenTransferPolicyNotSet()
const ZF_E_LOOP = 0xa1eaf730;           // InvalidClosedLoopConfig()
const ZF_E_ADMIN = 0xb5eba9f0;          // InvalidAdmin()
const ZF_E_SEQ = 0x52013e33;            // InvalidSequencerSet()
const ZF_E_INIT = 0x0dc149f0;           // AlreadyInitialized()
const ZF_E_META = 0x524d4f38;           // TokenMetadataTooLong()
const ZF_CREATION_GAS = 15000000;
// Loop bound for anything sized by calldata or a stored length: every
// iteration is either a calldata word (a precompile input is under 8 MiB
// within the 30M transaction gas cap) or a metered storage access (at least
// 100 gas), so gas runs out long before the fuel does.
const ZF_FUEL = 16777216;

var zc_inited: u64;
var zc_w: u64;           // scratch words zc_w + 32k, k < 24
var zc_portal: u64;      // portal address (32)
var zc_ver: u64;         // 0x5a56.. (32)
var zc_msg: u64;         // 0x5a4d.. (32)
var zc_impl_code: u64;   // proxy runtime (45)
var zc_topics: u64;      // 6 event topics
var zc_ev: u64;          // event data / hashing buffer
var zc_evt: u64;         // event topics (4 words)
var zc_str: u64;         // name, symbol, currency (3 x 32), lengths in zc_sl
var zc_sl: [u64; 3];
var zc_scr: u64;         // grown scratch: sort records and flags
var zc_scr_cap: u64;
var zc_lb: u64;          // grown scratch: the lossy rpcUrl
var zc_lb_cap: u64;
var zc_flg: u64;         // per list entry: 1 when an earlier entry of its list is equal
// decoded lists: pointer to the first element word and count
var zc_al: u64;
var zc_aln: u64;
var zc_gw: u64;
var zc_gwn: u64;
var zc_sq: u64;
var zc_sqn: u64;
var zc_rp: u64;          // rpcUrl bytes / length
var zc_rn: u64;
var zc_lp: u64;          // zc_list result
var zc_ln: u64;

var zc_code_hex: [u8; 90] = "363d3d373d3d3d363d735ad10000000000000000000000000000000000005af43d82803e903d91602b57fd5bf3";
var zc_topic_hex: [u8; 384] = "3e5479494e0a078954a7ff8437aeca3bf7519b51a2fc06b3821251147ff9c5f79282e5956b9751944c6e527bb3fa37aed57d3cfb67979c8962f561a194fc0bc50e49bd8bbce34618e6af3bb74d587a65fa2a594df80b7cc21d690ee78c6d7a692359a069f5d7871f8f60ad861112ebe12dcf2ba55225c32ec04564d494afc69b4ac4dcc08b0c26c3fb6b58c64c1392b7934b1ce6b0382a5986ea5c3de795e0534f2c5b8ee43ce856328b02e8d2b193126eb1c13f34475bd902ecb9a1eaa826a4";
const ZC_T_MODES = 0;
const ZC_T_SEQSET = 1;
const ZC_T_LEADER = 2;
const ZC_T_ROLE = 3;
const ZC_T_TOKEN = 4;
const ZC_T_CREATED = 5;

fn zc_init() -> u64 {
    if zc_inited == 1 {
        return 0;
    }
    zc_inited = 1;
    zc_w = arena_alloc(32 * 24);
    zc_portal = arena_alloc(32);
    zc_ver = np_c20(0x5a560000);
    zc_msg = np_c20(0x5a4d0000);
    zc_impl_code = arena_alloc(48);
    let i = 0;
    while i < 45 fuel 45 {
        store8(zc_impl_code + i, hex_val(zc_code_hex[2 * i]) * 16 + hex_val(zc_code_hex[2 * i + 1]));
        i = i + 1;
    }
    zc_topics = arena_alloc(32 * 6);
    i = 0;
    while i < 192 fuel 192 {
        store8(zc_topics + i, hex_val(zc_topic_hex[2 * i]) * 16 + hex_val(zc_topic_hex[2 * i + 1]));
        i = i + 1;
    }
    zc_ev = arena_alloc(8192);
    zc_evt = arena_alloc(128);
    zc_str = arena_alloc(3 * 32);
    return 0;
}

// A region of at least nb bytes (regions only grow; sized by calldata).
fn zc_region(nb: u64) -> u64 {
    let c = 65536;
    while c < nb fuel 64 {
        c = c * 2;
    }
    return mmap(c);
}

fn zc_scratch(nb: u64) -> u64 {
    if nb > zc_scr_cap {
        zc_scr = zc_region(nb);
        zc_scr_cap = nb;
    }
    return zc_scr;
}

// ---- UTF-8 (core::str::from_utf8, String::from_utf8_lossy) ----

// The length of the well-formed sequence at p[i..n], or 0 when the bytes
// there are not one; zc_bad then holds how many bytes from_utf8_lossy
// replaces with one U+FFFD (the maximal valid prefix, at least 1).
var zc_bad: u64;
fn zc_utf8_seq(p: u64, i: u64, n: u64) -> u64 {
    let b = load8(p + i);
    if b < 0x80 {
        return 1;
    }
    let need = 0;
    let lo = 0x80;
    let hi = 0xbf;
    if b >= 0xc2 && b <= 0xdf { need = 1; }
    else if b == 0xe0 { need = 2; lo = 0xa0; }
    else if b >= 0xe1 && b <= 0xef { need = 2; if b == 0xed { hi = 0x9f; } }
    else if b == 0xf0 { need = 3; lo = 0x90; }
    else if b >= 0xf1 && b <= 0xf3 { need = 3; }
    else if b == 0xf4 { need = 3; hi = 0x8f; }
    if need == 0 {
        zc_bad = 1;
        return 0;
    }
    let j = 1;
    while j <= need fuel 4 {
        if i + j >= n {
            zc_bad = j;                         // truncated: the rest is one U+FFFD
            return 0;
        }
        let c = load8(p + i + j);
        if c < lo || c > hi {
            zc_bad = j;
            return 0;
        }
        lo = 0x80;
        hi = 0xbf;
        j = j + 1;
    }
    return need + 1;
}

// 1 when p[0..n] is valid UTF-8.
fn zc_utf8_ok(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ZF_FUEL {
        let k = zc_utf8_seq(p, i, n);
        if k == 0 {
            return 0;
        }
        i = i + k;
    }
    return 1;
}

// String::from_utf8_lossy(p[0..n]) into dst (room for 3n bytes): its length.
fn zc_utf8_lossy(p: u64, n: u64, dst: u64) -> u64 {
    let i = 0;
    let o = 0;
    while i < n fuel ZF_FUEL {
        let k = zc_utf8_seq(p, i, n);
        if k == 0 {
            store8(dst + o, 0xef);
            store8(dst + o + 1, 0xbf);
            store8(dst + o + 2, 0xbd);
            o = o + 3;
            i = i + zc_bad;
        } else {
            hd_copy(dst + o, p + i, k);
            o = o + k;
            i = i + k;
        }
    }
    return o;
}

fn zc_wd(k: u64) -> u64 {
    return zc_w + 32 * k;
}

// The address[] at tuple offset word ow (tuple at tb, calldata end ce) into
// zc_lp / zc_ln: 1 ok, 0 decode error. Any length the calldata holds.
fn zc_list(tb: u64, ow: u64, ce: u64) -> u64 {
    if hd_iszero(ow, 24) == 0 {
        return 0;
    }
    let off = np_be(ow + 24, 8);
    if off > ce - tb || tb + off + 32 > ce {
        return 0;
    }
    let lp = tb + off;
    if hd_iszero(lp, 24) == 0 {
        return 0;
    }
    let l = np_be(lp + 24, 8);
    if l > (ce - lp) / 32 || lp + 32 + 32 * l > ce {
        return 0;
    }
    let i = 0;
    while i < l fuel ZF_FUEL {
        if hd_iszero(lp + 32 + 32 * i, 12) == 0 {
            return 0;
        }
        i = i + 1;
    }
    zc_lp = lp + 32;
    zc_ln = l;
    return 1;
}

// Address element i of a decoded list (20 bytes).
fn zc_el(p: u64, i: u64) -> u64 {
    return p + 32 * i + 12;
}

// 1 when a20 is one of the n addresses at list p.
fn zc_in(p: u64, n: u64, a20: u64) -> u64 {
    let i = 0;
    while i < n fuel ZF_FUEL {
        if hd_eq(zc_el(p, i), a20, 20) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

// load_bytes_like of the string at slot s32 of account a20: its length,
// with the bytes in dst (32) when it is 31 bytes or shorter (longer metadata
// is TokenMetadataTooLong, so only its chunk reads matter); r into zc_r.
var zc_r: u64;
fn zc_load_str(a20: u64, s32: u64, dst: u64) -> u64 {
    let v = zc_wd(0);
    zc_r = np_sload(a20, s32, v);
    if zc_r != NP_OK {
        return 0;
    }
    if (load8(v + 31) & 1) == 0 {
        let l = load8(v + 31) / 2;
        if l > 31 {
            // calc_string_length's Fatal: TIP-20 strings are written by
            // store_bytes_like, so a short form never says more than 31.
            zc_r = np_uns(69);
            return 0;
        }
        hd_copy(dst, v, l);
        return l;
    }
    let l = vc_long_len(v);
    if l == 0xffffffffffffffff {
        zc_r = vc_panic(0x11);                  // calc_string_length UnderOverflow
        return 0;
    }
    let ds = zc_wd(1);
    let ck = zc_wd(2);
    keccak256(s32, 32, ds);
    let i = 0;
    while i * 32 < l fuel ZF_FUEL {
        vc_slot(ck, ds, i);
        zc_r = np_sload(a20, ck, v);
        if zc_r != NP_OK {
            return 0;
        }
        if l <= 31 {
            hd_copy(dst, v, l);
        }
        i = i + 1;
    }
    return l;
}

// store_bytes_like(p[0..l]) at slot s32 of a20, FULL context (T5+: the old
// head read first and a longer old tail zeroed).
fn zc_store_str(a20: u64, s32: u64, p: u64, l: u64) -> u64 {
    let v = zc_wd(3);
    let ds = zc_wd(4);
    let ck = zc_wd(5);
    let r = NP_OK;
    let nch = 0;
    if l > 31 {
        nch = (l + 31) / 32;
    }
    if gas_tempo >= TEMPO_T5 {
        r = np_sload(a20, s32, v);
        if r != NP_OK {
            return r;
        }
        if (load8(v + 31) & 1) != 0 {
            let pl = vc_long_len(v);
            if pl == 0xffffffffffffffff {
                return vc_panic(0x11);          // calc_string_length UnderOverflow
            }
            let pch = (pl + 31) / 32;
            if pch > nch {
                keccak256(s32, 32, ds);
                hd_zero(v, 32);
                let j = nch;
                while j < pch fuel ZF_FUEL {
                    vc_slot(ck, ds, j);
                    r = np_sstore(a20, ck, v);
                    if r != NP_OK {
                        return r;
                    }
                    j = j + 1;
                }
            }
        }
    }
    hd_zero(v, 32);
    if l <= 31 {
        hd_copy(v, p, l);
        store8(v + 31, l * 2);
        return np_sstore(a20, s32, v);
    }
    hd_put64be(v + 24, l * 2 + 1);
    r = np_sstore(a20, s32, v);
    if r != NP_OK {
        return r;
    }
    keccak256(s32, 32, ds);
    let i = 0;
    while i < nch fuel ZF_FUEL {
        vc_slot(ck, ds, i);
        hd_zero(v, 32);
        let c = l - i * 32;
        if c > 32 {
            c = 32;
        }
        hd_copy(v, p + i * 32, c);
        r = np_sstore(a20, ck, v);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// Vec<Address>::store at length slot s32 of a20 (FULL: T5+ clears a longer
// old tail first): the n addresses of list p.
fn zc_store_list(a20: u64, s32: u64, p: u64, n: u64) -> u64 {
    let v = zc_wd(6);
    let ds = zc_wd(7);
    let ck = zc_wd(8);
    keccak256(s32, 32, ds);
    let r = NP_OK;
    if gas_tempo >= TEMPO_T5 {
        r = np_sload(a20, s32, v);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(v, 28) == 0 {
            return vc_panic(0x11);              // load_checked_len past u32
        }
        let pl = np_be(v + 24, 8);
        if pl > n {
            hd_zero(v, 32);
            let j = n;
            while j < pl fuel ZF_FUEL {
                vc_slot(ck, ds, j);
                r = np_sstore(a20, ck, v);
                if r != NP_OK {
                    return r;
                }
                j = j + 1;
            }
        }
    }
    np_u64_32(v, n);
    r = np_sstore(a20, s32, v);
    if r != NP_OK {
        return r;
    }
    let i = 0;
    while i < n fuel ZF_FUEL {
        vc_slot(ck, ds, i);
        hd_zero(v, 12);
        hd_copy(v + 12, zc_el(p, i), 20);
        r = np_sstore(a20, ck, v);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// Read-modify-write of nb bytes (value val, big-endian at byte index off)
// of slot 'slot' of a20.
fn zc_put(a20: u64, slot: u64, off: u64, nb: u64, val: u64) -> u64 {
    let k = zc_wd(9);
    let v = zc_wd(10);
    np_u64_32(k, slot);
    let r = np_sload(a20, k, v);
    if r != NP_OK {
        return r;
    }
    let i = 0;
    while i < nb fuel 8 {
        store8(v + off + nb - 1 - i, (val >> (8 * i)) & 255);
        i = i + 1;
    }
    return np_sstore(a20, k, v);
}

// The same for a 20-byte address at bytes off..off+19.
fn zc_put_addr(a20: u64, slot: u64, off: u64, x20: u64) -> u64 {
    let k = zc_wd(9);
    let v = zc_wd(10);
    np_u64_32(k, slot);
    let r = np_sload(a20, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(v + off, x20, 20);
    return np_sstore(a20, k, v);
}

// role[a20] = role (portal mapping 20).
fn zc_role(a20: u64, role: u64) -> u64 {
    let k = zc_wd(11);
    let v = zc_wd(12);
    hd_map(k, a20, 20, 20);
    np_u64_32(v, role);
    return np_sstore(zc_portal, k, v);
}

fn zc_emit(a20: u64, t: u64, ntop: u64, n: u64) -> u64 {
    hd_copy(zc_evt, zc_topics + 32 * t, 32);
    return np_emit(a20, ntop, zc_evt, zc_ev, n);
}

fn zc_t_addr(k: u64, a20: u64) -> u64 {
    hd_zero(zc_evt + 32 * k, 12);
    hd_copy(zc_evt + 32 * k + 12, a20, 20);
    return 0;
}

// An ABI address[] of list p at zc_ev + at; returns the bytes written.
fn zc_d_list(at: u64, p: u64, n: u64) -> u64 {
    np_u64_32(zc_ev + at, n);
    let i = 0;
    while i < n fuel 8 {
        hd_zero(zc_ev + at + 32 + 32 * i, 12);
        hd_copy(zc_ev + at + 44 + 32 * i, zc_el(p, i), 20);
        i = i + 1;
    }
    return 32 + 32 * n;
}

fn zc_d_str(at: u64, p: u64, l: u64) -> u64 {
    np_u64_32(zc_ev + at, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(zc_ev + at + 32, w);
    hd_copy(zc_ev + at + 32, p, l);
    return 32 + w;
}

// ---- validate_closed_loop_config over allowedAccounts (list 0),
// zoneGateways (1) and sequencers (2), sorted: O(n log n) for lists of any
// length. A record is 16 bytes: the address's calldata pointer, then
// list << 32 | index.

// 1 when record a sorts before record b (address bytes, then list, index).
fn zc_rec_lt(a: u64, b: u64) -> u64 {
    let pa = load64(a);
    let pb = load64(b);
    let x = np_be(pa, 8);
    let y = np_be(pb, 8);
    if x != y {
        return x < y;
    }
    x = np_be(pa + 8, 8);
    y = np_be(pb + 8, 8);
    if x != y {
        return x < y;
    }
    x = np_be(pa + 16, 4);
    y = np_be(pb + 16, 4);
    if x != y {
        return x < y;
    }
    return load64(a + 8) < load64(b + 8);
}

fn zc_rec_swap(a: u64, b: u64) -> u64 {
    let t0 = load64(a);
    let t1 = load64(a + 8);
    store64(a, load64(b));
    store64(a + 8, load64(b + 8));
    store64(b, t0);
    store64(b + 8, t1);
    return 0;
}

fn zc_sift(base: u64, root: u64, m: u64) -> u64 {
    let r = root;
    while 1 fuel 64 {
        let c = 2 * r + 1;
        if c >= m {
            return 0;
        }
        if c + 1 < m {
            if zc_rec_lt(base + 16 * c, base + 16 * (c + 1)) {
                c = c + 1;
            }
        }
        if zc_rec_lt(base + 16 * r, base + 16 * c) == 0 {
            return 0;
        }
        zc_rec_swap(base + 16 * r, base + 16 * c);
        r = c;
    }
    return 0;
}

// Heap sort of m records at base.
fn zc_sort(base: u64, m: u64) -> u64 {
    if m < 2 {
        return 0;
    }
    let i = m / 2;
    while i > 0 fuel ZF_FUEL {
        i = i - 1;
        zc_sift(base, i, m);
    }
    let e = m - 1;
    while e > 0 fuel ZF_FUEL {
        zc_rec_swap(base, base + 16 * e);
        zc_sift(base, 0, e);
        e = e - 1;
    }
    return 0;
}

fn zc_put_recs(base: u64, at: u64, list: u64, p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel ZF_FUEL {
        store64(base + 16 * (at + i), zc_el(p, i));
        store64(base + 16 * (at + i) + 8, (list << 32) | i);
        i = i + 1;
    }
    return 0;
}

// The closed-loop check after the messenger one: 1 when the lists violate
// it. T11+: any address twice across the three lists. Before: a gateway
// that is an account, or a sequencer that is either (repeats within a list
// are allowed). Sets zc_flg for every entry that repeats an earlier entry
// of its own list (the RoleUpdated events' previous role).
fn zc_closed_loop() -> u64 {
    let m = zc_aln + zc_gwn + zc_sqn;
    let base = zc_scratch(17 * m + 64);
    zc_flg = base + 16 * m;
    hd_zero(zc_flg, m);
    zc_put_recs(base, 0, 0, zc_al, zc_aln);
    zc_put_recs(base, zc_aln, 1, zc_gw, zc_gwn);
    zc_put_recs(base, zc_aln + zc_gwn, 2, zc_sq, zc_sqn);
    zc_sort(base, m);
    let s = 0;
    while s < m fuel ZF_FUEL {
        let e = s + 1;
        while e < m fuel ZF_FUEL {
            if hd_eq(load64(base + 16 * e), load64(base + 16 * s), 20) == 0 {
                break;
            }
            e = e + 1;
        }
        if e - s > 1 && gas_tempo >= TEMPO_T11 {
            return 1;
        }
        let seen = 0;                           // lists present, bit per list
        let j = s;
        while j < e fuel ZF_FUEL {
            let key = load64(base + 16 * j + 8);
            let list = key >> 32;
            let idx = key & 0xffffffff;
            if (seen & (1 << list)) != 0 {
                let off = idx;
                if list >= 1 { off = off + zc_aln; }
                if list == 2 { off = off + zc_gwn; }
                store8(zc_flg + off, 1);
            }
            seen = seen | (1 << list);
            j = j + 1;
        }
        if (seen & 3) == 3 || ((seen & 4) != 0 && (seen & 3) != 0) {
            return 1;
        }
        s = e;
    }
    return 0;
}

// RoleUpdated(account, prev, next) on the portal.
fn zc_ev_role(a20: u64, prev: u64, next: u64) -> u64 {
    zc_t_addr(1, a20);
    np_u64_32(zc_ev, prev);
    np_u64_32(zc_ev + 32, next);
    return zc_emit(zc_portal, ZC_T_ROLE, 2, 64);
}

fn zc_create(caller20: u64, inp: u64, n: u64) -> u64 {
    zc_init();
    // decode CreateZoneParams
    if np_need(n, 1) == 0 || hd_iszero(np_arg(inp, 0), 24) == 0 {
        return np_rev_empty();
    }
    let ce = inp + n;
    let toff = np_be(np_arg(inp, 0) + 24, 8);
    if toff > n || 4 + toff + 9 * 32 > n {
        return np_rev_empty();
    }
    let tb = inp + 4 + toff;
    let tok = tb + 12;
    if hd_iszero(tb, 12) == 0 || hd_iszero(tb + 160, 12) == 0 {
        return np_rev_empty();
    }
    if hd_iszero(tb + 32, 31) == 0 || load8(tb + 63) > 1 || hd_iszero(tb + 64, 31) == 0 || load8(tb + 95) > 1 {
        return np_rev_empty();
    }
    if hd_iszero(tb + 224, 31) == 0 {
        return np_rev_empty();
    }
    let access = load8(tb + 63);
    let gateway = load8(tb + 95);
    let admin = tb + 172;
    let threshold = load8(tb + 255);
    if zc_list(tb, tb + 96, ce) == 0 {
        return np_rev_empty();
    }
    zc_al = zc_lp;
    zc_aln = zc_ln;
    if zc_list(tb, tb + 128, ce) == 0 {
        return np_rev_empty();
    }
    zc_gw = zc_lp;
    zc_gwn = zc_ln;
    if zc_list(tb, tb + 192, ce) == 0 {
        return np_rev_empty();
    }
    zc_sq = zc_lp;
    zc_sqn = zc_ln;
    // rpcUrl
    let ow = tb + 256;
    if hd_iszero(ow, 24) == 0 {
        return np_rev_empty();
    }
    let ro = np_be(ow + 24, 8);
    if ro > ce - tb || tb + ro + 32 > ce || hd_iszero(tb + ro, 24) == 0 {
        return np_rev_empty();
    }
    zc_rn = np_be(tb + ro + 24, 8);
    zc_rp = tb + ro + 32;
    if zc_rn > ce - zc_rp {
        return np_rev_empty();
    }
    // sol_data::String: invalid UTF-8 fails strict decoding (T11+); before
    // T11 detokenize keeps String::from_utf8_lossy of the bytes.
    if zc_utf8_ok(zc_rp, zc_rn) == 0 {
        if gas_tempo >= TEMPO_T11 {
            return np_rev_empty();
        }
        if 3 * zc_rn + 64 > zc_lb_cap {
            zc_lb_cap = 3 * zc_rn + 64;
            zc_lb = zc_region(zc_lb_cap);
        }
        zc_rn = zc_utf8_lossy(zc_rp, zc_rn, zc_lb);
        zc_rp = zc_lb;
    }
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    r = np_use(ZF_CREATION_GAS);
    if r != NP_OK {
        return r;
    }
    let a = np_zf_a();
    let k0 = zc_wd(13);
    let v0 = zc_wd(14);
    np_u64_32(k0, 0);
    r = np_sload(a, k0, v0);                    // owner()
    if r != NP_OK {
        return r;
    }
    if hd_eq(v0 + 8, caller20, 20) == 0 {
        return np_rev(ZF_E_NOT_OWNER);
    }
    // TIP20Factory::is_tip20
    if np_is_tip20(tok) == 0 {
        return np_rev(ZF_E_TOKEN);
    }
    r = np_acct_code(tok);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return np_rev(ZF_E_TOKEN);
    }
    // TIP403 token_transfer_policies[token].is_set
    let k1 = zc_wd(15);
    let v1 = zc_wd(16);
    hd_map(k1, tok, 20, 4);
    r = np_sload(np_a_403, k1, v1);
    if r != NP_OK {
        return r;
    }
    if load8(v1 + 23) == 0 {
        return np_rev(ZF_E_POLICY);
    }
    // validate_closed_loop_config
    if zc_in(zc_al, zc_aln, zc_msg) {
        return np_rev(ZF_E_LOOP);
    }
    if gas_tempo >= TEMPO_T11 {
        // has_duplicates_metered: 20 gas per item
        r = np_use(20 * (zc_aln + zc_gwn + zc_sqn));
        if r != NP_OK {
            return r;
        }
    }
    if zc_closed_loop() {
        return np_rev(ZF_E_LOOP);
    }
    if hd_iszero(admin, 20) {
        return np_rev(ZF_E_ADMIN);
    }
    // validate_sequencer_set
    if zc_sqn == 0 || zc_sqn > 8 || threshold == 0 || threshold > zc_sqn {
        return np_rev(ZF_E_SEQ);
    }
    let i = 0;
    while i < zc_sqn fuel 8 {
        let x = zc_el(zc_sq, i);
        if hd_iszero(x, 20) || zc_in(zc_sq, i, x) {
            return np_rev(ZF_E_SEQ);
        }
        i = i + 1;
    }
    // next_zone_id
    r = np_sload(a, k0, v0);
    if r != NP_OK {
        return r;
    }
    let zid = np_be(v0 + 28, 4);
    hd_zero(zc_portal, 32);
    store8(zc_portal, 0x5a);
    store8(zc_portal + 1, 0xd0);
    hd_put64be(zc_portal + 12, zid);
    // token metadata: name 2, symbol 3, currency 4
    i = 0;
    while i < 3 fuel 3 {
        let ks = zc_wd(17);
        np_u64_32(ks, 2 + i);
        zc_sl[i] = zc_load_str(tok, ks, zc_str + 32 * i);
        if zc_r != NP_OK {
            return zc_r;
        }
        i = i + 1;
    }
    i = 0;
    while i < 3 fuel 3 {
        if zc_sl[i] > 31 {
            return np_rev(ZF_E_META);
        }
        i = i + 1;
    }
    // token_enablement_hash = keccak(abi.encode(bytes32(0), token, name, symbol, currency))
    hd_zero(zc_ev, 64);
    hd_copy(zc_ev + 44, tok, 20);
    let at = 160;
    i = 0;
    while i < 3 fuel 3 {
        np_u64_32(zc_ev + 64 + 32 * i, at);
        at = at + zc_d_str(at, zc_str + 32 * i, zc_sl[i]);
        i = i + 1;
    }
    let teh = zc_wd(18);
    keccak256(zc_ev, at, teh);
    if zid == 0xffffffff {
        return vc_panic(0x11);                  // zone_id.checked_add(1): UnderOverflow
    }
    // next_zone_id.write(zone_id + 1)
    r = zc_put(a, 0, 28, 4, zid + 1);
    if r != NP_OK {
        return r;
    }
    // ZonePortalStorage::initialize
    let p = zc_portal;
    let k2 = zc_wd(19);
    let v2 = zc_wd(20);
    np_u64_32(k2, 16);
    r = np_sload(p, k2, v2);
    if r != NP_OK {
        return r;
    }
    if load8(v2 + 11) != 0 {
        return np_rev(ZF_E_INIT);
    }
    r = np_use(45 * gp(GP_CODE_DEPOSIT));
    if r != NP_OK {
        return r;
    }
    let aw = np_tw(47);
    w_from_be(aw, p, 0, 20);
    let ai = sx_slot(aw);
    sx_warm_acct(ai);
    let cb = sx_halloc(45);
    hd_copy(cb, zc_impl_code, 45);
    sx_make_live(ai);
    sx_set_code(ai, cb, 45);
    // admin 0
    np_u64_32(k2, 0);
    hd_zero(v2, 12);
    hd_copy(v2 + 12, admin, 20);
    r = np_sstore(p, k2, v2);
    if r != NP_OK {
        return r;
    }
    // token_configs[token] = { enabled, deposits_active }
    hd_map(k2, tok, 20, 6);
    hd_zero(v2, 32);
    store8(v2 + 31, 1);
    store8(v2 + 30, 1);
    r = np_sstore(p, k2, v2);
    if r != NP_OK {
        return r;
    }
    // enabled_tokens = [token]
    let one = zc_wd(21);
    hd_zero(one, 32);
    hd_copy(one + 12, tok, 20);
    np_u64_32(k2, 7);
    r = zc_store_list(p, k2, one, 1);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k2, 12);
    r = zc_store_str(p, k2, zc_rp, zc_rn);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 15, 28, 4, zid);
    if r != NP_OK {
        return r;
    }
    r = zc_put_addr(p, 15, 8, zc_msg);
    if r != NP_OK {
        return r;
    }
    r = zc_put_addr(p, 16, 12, zc_ver);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 16, 11, 1, 1);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 16, 2, 1, threshold);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k2, 18);
    r = zc_store_list(p, k2, zc_sq, zc_sqn);
    if r != NP_OK {
        return r;
    }
    i = 0;
    while i < zc_sqn fuel 8 {
        r = zc_role(zc_el(zc_sq, i), 1);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    r = zc_put(p, 21, 31, 1, access);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 21, 30, 1, gateway);
    if r != NP_OK {
        return r;
    }
    r = zc_put_addr(p, 23, 12, zc_el(zc_sq, 0));
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 23, 4, 8, 1);
    if r != NP_OK {
        return r;
    }
    let bn = load64(np_env + BE_NUMBER);
    r = zc_put(p, 24, 24, 8, bn);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 24, 0, 8, bn);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 25, 24, 8, 1);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k2, 26);
    r = np_sstore(p, k2, teh);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= TEMPO_T13 {
        r = zc_put(p, 28, 23, 1, 1);
        if r != NP_OK {
            return r;
        }
    }
    i = 0;
    while i < zc_gwn fuel ZF_FUEL {
        r = zc_role(zc_el(zc_gw, i), 3);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    i = 0;
    while i < zc_aln fuel ZF_FUEL {
        r = zc_role(zc_el(zc_al, i), 2);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    // zones[zone_id] = ZoneInfoStorage
    let kz = zc_wd(22);
    let zk = zc_wd(23);
    np_u64_32(zk, zid);
    hd_map(kz, zk + 28, 4, 1);
    hd_zero(v2, 32);
    hd_put64be(v2 + 24, zid);
    hd_copy(v2 + 8, p, 20);
    store8(v2 + 7, access);
    store8(v2 + 6, gateway);
    r = np_sstore(a, kz, v2);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 1);
    hd_zero(v2, 12);
    hd_copy(v2 + 12, admin, 20);
    r = np_sstore(a, k2, v2);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 2);
    r = zc_store_list(a, k2, zc_sq, zc_sqn);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 3);
    hd_zero(v2, 32);
    store8(v2 + 31, threshold);
    hd_copy(v2 + 11, zc_ver, 20);
    r = np_sstore(a, k2, v2);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 4);
    r = zc_store_str(a, k2, zc_rp, zc_rn);
    if r != NP_OK {
        return r;
    }
    // portal events
    np_u64_32(zc_ev, access);
    np_u64_32(zc_ev + 32, gateway);
    r = zc_emit(p, ZC_T_MODES, 1, 64);
    if r != NP_OK {
        return r;
    }
    np_u64_32(zc_evt + 32, 0);
    np_u64_32(zc_ev, threshold);
    np_u64_32(zc_ev + 32, 64);
    let dn = 64 + zc_d_list(64, zc_sq, zc_sqn);
    r = zc_emit(p, ZC_T_SEQSET, 2, dn);
    if r != NP_OK {
        return r;
    }
    hd_zero(zc_evt + 32, 32);
    zc_t_addr(2, zc_el(zc_sq, 0));
    np_u64_32(zc_evt + 96, 1);
    np_u64_32(zc_ev, bn);
    r = zc_emit(p, ZC_T_LEADER, 4, 32);
    if r != NP_OK {
        return r;
    }
    // previous roles: a repeat of an earlier entry of the same list (the
    // closed-loop check rules out an address in both lists)
    i = 0;
    while i < zc_gwn fuel ZF_FUEL {
        r = zc_ev_role(zc_el(zc_gw, i), 3 * load8(zc_flg + zc_aln + i), 3);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    i = 0;
    while i < zc_aln fuel ZF_FUEL {
        r = zc_ev_role(zc_el(zc_al, i), 2 * load8(zc_flg + i), 2);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    zc_t_addr(1, tok);
    at = 96;
    i = 0;
    while i < 3 fuel 3 {
        np_u64_32(zc_ev + 32 * i, at);
        at = at + zc_d_str(at, zc_str + 32 * i, zc_sl[i]);
        i = i + 1;
    }
    r = zc_emit(p, ZC_T_TOKEN, 2, at);
    if r != NP_OK {
        return r;
    }
    // ZoneCreated(zoneId, portal, initialToken, accessMode, gatewayMode,
    // admin, sequencers, threshold, verifier)
    np_u64_32(zc_evt + 32, zid);
    zc_t_addr(2, p);
    hd_zero(zc_ev, 12);
    hd_copy(zc_ev + 12, tok, 20);
    np_u64_32(zc_ev + 32, access);
    np_u64_32(zc_ev + 64, gateway);
    hd_zero(zc_ev + 96, 12);
    hd_copy(zc_ev + 108, admin, 20);
    np_u64_32(zc_ev + 128, 224);
    np_u64_32(zc_ev + 160, threshold);
    hd_zero(zc_ev + 192, 12);
    hd_copy(zc_ev + 204, zc_ver, 20);
    dn = 224 + zc_d_list(224, zc_sq, zc_sqn);
    r = zc_emit(a, ZC_T_CREATED, 3, dn);
    if r != NP_OK {
        return r;
    }
    np_u64_32(np_out, zid);
    hd_zero(np_out + 32, 12);
    hd_copy(np_out + 44, p, 20);
    np_out_len = 64;
    return NP_OK;
}

