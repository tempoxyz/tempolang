// node pc_zone.tl: ZoneFactory 0x5af2.. (TIP-1091, T10+) createZone at the
// node level; transferOwnership, owner(), nextZoneId() and isZonePortal()
// are generated (pc_lg_zone_factory.tl), the view zones() is pc_sys.tl's
// np_zone_factory. Reference: tempoxyz/tempo
// crates/precompiles/src/zone_factory/{mod.rs,dispatch.rs,portal.rs}.
//
// Layout (#[contract] ZoneFactory): slot 0 next_zone_id u32 bytes 28..31 |
// owner bytes 8..27; zones 1 (Mapping<u32, ZoneInfoStorage>).

// The calls tlg_zone_factory_abi (pc_lg_zone_factory.tl, generated from
// examples/precompiles/zone_factory.tl) leaves here, after it charged the
// input and checked the selector's arguments: createZone and zones().
@total @span(c20, 20, inp, n) fn np_zf_rest(c20: u64, inp: u64, n: u64, sel: u64) -> u64 {
    if sel == 0x89677d9e {
        return zc_create(c20, inp, n);
    }
    return np_zone_factory(c20, inp, n, sel);
}

const ZF_E_NOT_OWNER = 0x30cd7471;      // NotOwner()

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
// The longest createZone input (16 MiB): more costs over 67M gas as
// calldata (4 a byte) and far more as memory, past the 30M transaction cap
// (T1+) and the 50M RPC cap, so a list holds fewer than ZC_LMAX addresses
// and the three lists fewer than ZC_MMAX between them.
const ZF_MAXN = 16777216;
const ZC_LMAX = 524288;                 // ZF_MAXN / 32
const ZC_MMAX = 1572864;                // 3 ZC_LMAX
// The closed-loop check's scratch: ZC_MMAX 16-byte records, then a flag
// byte per list entry at ZC_FLG, and the old slack.
const ZC_FLG = 25165824;                // 16 ZC_MMAX
const ZC_SCR_N = 26738752;              // 17 ZC_MMAX + 64
const ZC_LZN = 50331712;                // 3 ZF_MAXN + 64: from_utf8_lossy's rpcUrl
const ZC_EVN = 8192;                    // event data / hashing buffer
const ZC_EVS = 8128;                    // ZC_EVN - 64: the last ABI string (head and word) zc_d_str writes

var zc_inited: u64;
var zc_w_buf: [u8; 768];                // scratch words zc_wd(k), k < 24
var zc_portalb: [u8; 32];               // portal address
var zc_verb: [u8; 32];                  // 0x5a56..
var zc_msgb: [u8; 32];                  // 0x5a4d..
var zc_codeb: [u8; 48];                 // proxy runtime (45)
var zc_topicb: [u8; 192];               // 6 event topics
var zc_evb: [u8; 8192];                 // event data / hashing buffer
var zc_evtb: [u8; 128];                 // event topics (4 words)
var zc_strb: [u8; 96];                  // name, symbol, currency (3 x 32), lengths in zc_sl
var zc_sl: [u64; 3];
var zc_scr: u64;                        // zc_scratch's region
var zc_scr_cap: u64;                    // its size once mapped (a high-water block)
var zc_lzp: u64;                        // zc_lzb's region
var zc_halt: [u8; 8];                   // zc_region's span after rt_fatal (never reached)
var zc_fa0: [u8; 32];                   // zc_fa's span after rt_fatal (never reached)
// decoded lists: offset of the first element word in the input, and count
var zc_al: u64;
@range(ZC_LMAX) var zc_aln: u64;
var zc_gw: u64;
@range(ZC_LMAX) var zc_gwn: u64;
var zc_sq: u64;
@range(ZC_LMAX) var zc_sqn: u64;
var zc_ro: u64;                         // rpcUrl's offset in the input
var zc_rlossy: u64;                     // 1: rpcUrl is from_utf8_lossy's, in zc_lzb
var zc_lp: u64;                         // zc_list result
@range(ZC_LMAX) var zc_ln: u64;

var zc_code_hex: [u8; 90] = "363d3d373d3d3d363d735ad10000000000000000000000000000000000005af43d82803e903d91602b57fd5bf3";
var zc_topic_hex: [u8; 384] = "3e5479494e0a078954a7ff8437aeca3bf7519b51a2fc06b3821251147ff9c5f79282e5956b9751944c6e527bb3fa37aed57d3cfb67979c8962f561a194fc0bc50e49bd8bbce34618e6af3bb74d587a65fa2a594df80b7cc21d690ee78c6d7a692359a069f5d7871f8f60ad861112ebe12dcf2ba55225c32ec04564d494afc69b4ac4dcc08b0c26c3fb6b58c64c1392b7934b1ce6b0382a5986ea5c3de795e0534f2c5b8ee43ce856328b02e8d2b193126eb1c13f34475bd902ecb9a1eaa826a4";
const ZC_T_MODES = 0;
const ZC_T_SEQSET = 1;
const ZC_T_LEADER = 2;
const ZC_T_ROLE = 3;
const ZC_T_TOKEN = 4;
const ZC_T_CREATED = 5;

@once @total fn zc_init() -> u64 {
    if zc_inited == 1 {
        return 0;
    }
    zc_inited = 1;
    hd_copy(bufaddr(zc_verb), np_c20(0x5a560000), 32);
    hd_copy(bufaddr(zc_msgb), np_c20(0x5a4d0000), 32);
    let i = 0;
    while i < 45 fuel 45 {
        store8(bufaddr(zc_codeb) + i, (hex_val(zc_code_hex[2 * i]) * 16 + hex_val(zc_code_hex[2 * i + 1])) & 255);
        i = i + 1;
    }
    i = 0;
    while i < 192 fuel 192 {
        store8(bufaddr(zc_topicb) + i, (hex_val(zc_topic_hex[2 * i]) * 16 + hex_val(zc_topic_hex[2 * i + 1])) & 255);
        i = i + 1;
    }
    return 0;
}

// The factory's account (np_zf_a: np_c20's 32 bytes), as a span.
@total @span(return, 20) fn zc_fa() -> u64 {
    np_zf_a();
    if np_zf_addr != 0 {
        return np_zf_addr;
    }
    // unreachable: np_zf_a sets it
    rt_fatal(98);
    return bufaddr(zc_fa0);
}

// A region of at least nb bytes (regions only grow; sized by calldata).
@total @span(return, nb) fn zc_region(nb: u64) -> u64 {
    let c = 65536;
    let k = 0;
    while k < 47 && c < nb fuel 64 {
        c = wmul(c, 2);
        k = k + 1;
    }
    let m = c;                          // the size mapped: a span of m bytes covers nb only when nb <= m
    if m < nb {
        rt_fatal(97);                   // nb above 2^63: halts where the old doubling overflowed
        return mem_sl(bufaddr(zc_halt), 8, 0, nb);
    }
    return nd_mmap(m);
}

// The closed-loop check's records and flags (ZC_SCR_N bytes), mapped on
// first use.
@total @span(return, ZC_SCR_N) fn zc_scratch() -> u64 {
    if zc_scr_cap < ZC_SCR_N {
        zc_scr = zc_region(ZC_SCR_N);
        zc_scr_cap = ZC_SCR_N;
    }
    if zc_scr != 0 {
        return zc_scr;
    }
    rt_fatal(97);                       // unreachable: zc_region halts rather than return 0
    return mem_sl(bufaddr(zc_halt), 8, 0, ZC_SCR_N);
}

// from_utf8_lossy's rpcUrl (ZC_LZN bytes: 3 per input byte), mapped on
// first use.
@once @total @span(return, ZC_LZN) fn zc_lzb() -> u64 {
    if zc_lzp != 0 {
        return zc_lzp;
    }
    zc_lzp = nd_mmap(ZC_LZN);
    if zc_lzp != 0 {
        return zc_lzp;
    }
    // unreachable: nd_mmap halts rather than return 0
    return nd_mmap(ZC_LZN);
}

@total @span(return, 32) @pre(k <= 23) fn zc_wd(k: u64) -> u64 {
    return bufaddr(zc_w_buf) + 32 * k;
}

// Token string i (name, symbol, currency): 32 bytes.
@total @span(return, 32) @pre(i < 3) fn zc_strw(i: u64) -> u64 {
    return bufaddr(zc_strb) + 32 * i;
}

@total @span(return, ZC_EVN) fn zc_evd() -> u64 {
    return bufaddr(zc_evb);
}

// Record j of the closed-loop check (16 bytes).
@total @span(return, 16) fn zc_rec(j: u64) -> u64 {
    return mem_sl(zc_scratch(), ZC_SCR_N, wmul(16, j), 16);
}

// The flag byte of list entry k (zc_closed_loop).
@total @span(return, 1) fn zc_flg(k: u64) -> u64 {
    return mem_sl(zc_scratch(), ZC_SCR_N, wadd(ZC_FLG, k), 1);
}

// The address[] at tuple word w (tuple at input offset to, its 9-word head
// inside the input) into zc_lp (the first element word's offset) / zc_ln:
// 1 ok, 0 decode error. Any length the calldata holds.
@total @span(inp, n) @pre(n <= ZF_MAXN && w <= 256) fn zc_list(inp: u64, n: u64, to: u64, w: u64) -> u64 {
    if to > n {
        return 0;                       // unreachable: the caller checked to + 288 <= n
    }
    let ow = mem_sl(inp, n, to + w, 32);
    if hd_iszero(ow, 24) == 0 {
        return 0;
    }
    let off = np_be(ow + 24, 8);
    if off > n - to || to + off + 32 > n {
        return 0;
    }
    let lo = to + off;
    if lo > n {
        return 0;                       // unreachable: to + off + 32 <= n
    }
    let lp = mem_sl(inp, n, lo, 32);
    if hd_iszero(lp, 24) == 0 {
        return 0;
    }
    let l = np_be(lp + 24, 8);
    if l > (n - lo) / 32 || lo + 32 + 32 * l > n {
        return 0;
    }
    if l > ZC_LMAX {
        return 0;                       // unreachable: l <= n / 32
    }
    zc_lp = lo + 32;
    zc_ln = l;
    return 1;
}

// Address element i of a decoded list at offset p of b (20 bytes).
@total @span(b, bn, return, 20) fn zc_el(b: u64, bn: u64, p: u64, i: u64) -> u64 {
    return mem_sl(b, bn, wadd(wadd(p, wmul(32, i)), 12), 20);
}

// 1 when a20 is one of the c addresses of list p of b.
@total @span(b, bn) @pre(c <= ZF_FUEL) fn zc_in(b: u64, bn: u64, p: u64, c: u64, a20: u64) -> u64 {
    let i = 0;
    while i < c fuel ZF_FUEL {
        if hd_eq(zc_el(b, bn, p, i), a20, 20) {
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
@total @span(a20, 20, s32, 32, dst, 32) fn zc_load_str(a20: u64, s32: u64, dst: u64) -> u64 {
    let v = zc_wd(0);
    zc_r = np_sload(a20, s32, v);
    if zc_r != NP_OK {
        return 0;
    }
    if (load8(v + 31) & 1) == 0 {
        let l = load8(v + 31) / 2;
        if l > 31 {
            // calc_string_length's Fatal; unreachable: TIP-20 strings are
            // written by store_bytes_like, so a short form never says more than 31.
            zc_r = np_uns(69);
            return 0;
        }
        hd_copy(dst, v, l);
        return l;
    }
    let l = vc_long_len(v);
    if l > 0xffffffff {                         // vc_long_len: past u32 is all ones
        zc_r = vc_panic(0x11);                  // calc_string_length UnderOverflow
        return 0;
    }
    let ds = zc_wd(1);
    let ck = zc_wd(2);
    keccak256(s32, 32, ds);
    // One warm SLOAD (100 gas) per chunk: past ZF_FUEL chunks (1.6e9 gas)
    // the reference runs out of gas first.
    let nc = (l + 31) / 32;
    if nc > ZF_FUEL {
        zc_r = NP_OOG;
        return 0;
    }
    let i = 0;
    while i < nc fuel ZF_FUEL {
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

// Vec<Address>::store at length slot s32 of a20 (FULL: T5+ clears a longer
// old tail first): the c addresses of list p of b.
@total @span(a20, 20, s32, 32, b, bn) @pre(c <= ZC_LMAX) fn zc_store_list(a20: u64, s32: u64, b: u64, bn: u64, p: u64, c: u64) -> u64 {
    let v = zc_wd(6);
    let ds = zc_wd(7);
    let ck = zc_wd(8);
    keccak256(s32, 32, ds);
    let r = NP_OK;
    if gas_tempo >= Fork.T5 {
        r = np_sload(a20, s32, v);
        if r != NP_OK {
            return r;
        }
        if hd_iszero(v, 28) == 0 {
            return vc_panic(0x11);              // load_checked_len past u32
        }
        let pl = np_be(v + 24, 8);
        if pl > c {
            // One SSTORE (100 gas at least) per cleared slot: past ZF_FUEL
            // of them (1.6e9 gas) the reference runs out of gas first.
            let nz = pl - c;
            if nz > ZF_FUEL {
                return NP_OOG;
            }
            hd_zero(v, 32);
            let k = 0;
            while k < nz fuel ZF_FUEL {
                vc_slot(ck, ds, c + k);
                r = np_sstore(a20, ck, v);
                if r != NP_OK {
                    return r;
                }
                k = k + 1;
            }
        }
    }
    np_u64_32(v, c);
    r = np_sstore(a20, s32, v);
    if r != NP_OK {
        return r;
    }
    let i = 0;
    while i < c fuel ZF_FUEL {
        vc_slot(ck, ds, i);
        hd_zero(v, 12);
        hd_copy(v + 12, zc_el(b, bn, p, i), 20);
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
@total @span(a20, 20) fn zc_put(a20: u64, slot: u64, off: u64, nb: u64, val: u64) -> u64 {
    if off > 32 || nb > 8 || nb > 32 - off {
        rt_fatal(97);                   // unreachable: callers name fixed fields
        return 0;
    }
    let k = zc_wd(9);
    let v = zc_wd(10);
    np_u64_32(k, slot);
    let r = np_sload(a20, k, v);
    if r != NP_OK {
        return r;
    }
    let e = off + nb;
    let i = 0;
    while i < nb fuel 8 {
        let at = wsub(wsub(e, 1), i);   // off + nb - 1 - i, i < nb
        if at >= 32 {
            rt_fatal(97);               // unreachable: off + nb <= 32
            return 0;
        }
        store8(v + at, (val >> (8 * i)) & 255);
        i = i + 1;
    }
    return np_sstore(a20, k, v);
}

// The same for a 20-byte address at bytes off..off+19.
@total @span(a20, 20, x20, 20) fn zc_put_addr(a20: u64, slot: u64, off: u64, x20: u64) -> u64 {
    if off > 12 {
        rt_fatal(97);                   // unreachable: callers name fixed fields
        return 0;
    }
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
@total @span(a20, 20) fn zc_role(a20: u64, role: u64) -> u64 {
    let k = zc_wd(11);
    let v = zc_wd(12);
    hd_map(k, a20, 20, 20);
    np_u64_32(v, role);
    return np_sstore(bufaddr(zc_portalb), k, v);
}

// Event t of a20 with ntop topics (topic 0 is t's, the rest as zc_evtb
// holds them) and the first n bytes of zc_evd.
@total @span(a20, 20) @pre(t <= 5 && ntop <= 4 && n <= ZC_EVN) fn zc_emit(a20: u64, t: u64, ntop: u64, n: u64) -> u64 {
    hd_copy(bufaddr(zc_evtb), bufaddr(zc_topicb) + 32 * t, 32);
    return np_emit(a20, ntop, bufaddr(zc_evtb), zc_evd(), n);
}

@total @span(a20, 20) fn zc_t_addr(k: u64, a20: u64) -> u64 {
    if k > 3 {
        rt_fatal(97);                   // unreachable: topics 1..3
        return 0;
    }
    let t = bufaddr(zc_evtb);
    hd_zero(t + 32 * k, 12);
    hd_copy(t + 32 * k + 12, a20, 20);
    return 0;
}

// An ABI address[] of the c addresses of list p (of the input) at
// zc_evd() + at; 32 + 32 c bytes.
@total @span(inp, n) @pre(at <= 224 && c <= 8) fn zc_d_list(inp: u64, n: u64, at: u64, p: u64, c: u64) -> u64 {
    let d = mem_sl(zc_evd(), ZC_EVN, at, 288);
    np_u64_32(d, c);
    let i = 0;
    while i < c fuel 8 {
        hd_zero(d + 32 + 32 * i, 12);
        hd_copy(d + 44 + 32 * i, zc_el(inp, n, p, i), 20);
        i = i + 1;
    }
    return 0;
}

// An ABI string of token string i (its l bytes) at zc_evd() + at; 32 bytes,
// and 32 more when l > 0.
@total @pre(at <= ZC_EVS && i < 3 && l <= 31) fn zc_d_str(at: u64, i: u64, l: u64) -> u64 {
    let d = mem_sl(zc_evd(), ZC_EVN, at, 64);
    np_u64_32(d, l);
    let w = (l + 31) / 32 * 32;
    hd_zero(d + 32, w);
    hd_copy(d + 32, zc_strw(i), l);
    return 0;
}

// The three token strings (lengths l0..l2) as ABI strings: their offsets
// (each relative to zc_evd()) in the words at hd, their bodies from at0.
@total @pre(hd <= 64 && at0 <= 160 && l0 <= 31 && l1 <= 31 && l2 <= 31) fn zc_d_strs(hd: u64, at0: u64, l0: u64, l1: u64, l2: u64) -> u64 {
    let ev = zc_evd();
    let a1 = at0 + 32 + (l0 + 31) / 32 * 32;
    let a2 = a1 + 32 + (l1 + 31) / 32 * 32;
    np_u64_32(ev + hd, at0);
    zc_d_str(at0, 0, l0);
    np_u64_32(ev + hd + 32, a1);
    zc_d_str(a1, 1, l1);
    np_u64_32(ev + hd + 64, a2);
    zc_d_str(a2, 2, l2);
    return 0;
}

// ---- validate_closed_loop_config over allowedAccounts (list 0),
// zoneGateways (1) and sequencers (2), sorted: O(n log n) for lists of any
// length. A record is 16 bytes: the address's offset in the input, then
// list << 32 | index.

// 1 when record a sorts before record b (address bytes, then list, index).
@total @span(inp, n, a, 16, b, 16) fn zc_rec_lt(inp: u64, n: u64, a: u64, b: u64) -> u64 {
    let pa = mem_sl(inp, n, load64(a), 20);
    let pb = mem_sl(inp, n, load64(b), 20);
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

@total @span(a, 16, b, 16) fn zc_rec_swap(a: u64, b: u64) -> u64 {
    let t0 = load64(a);
    let t1 = load64(a + 8);
    store64(a, load64(b));
    store64(a + 8, load64(b + 8));
    store64(b, t0);
    store64(b + 8, t1);
    return 0;
}

// Sift record root down the heap of the first m records.
@total @span(inp, n) @pre(m <= ZC_MMAX) fn zc_sift(inp: u64, n: u64, root: u64, m: u64) -> u64 {
    let r = root;
    let d = 0;
    while d < 64 fuel 64 {
        let c = wadd(wmul(2, r), 1);
        if c >= m {
            return 0;
        }
        if c + 1 < m {
            if zc_rec_lt(inp, n, zc_rec(c), zc_rec(c + 1)) {
                c = c + 1;
            }
        }
        if zc_rec_lt(inp, n, zc_rec(r), zc_rec(c)) == 0 {
            return 0;
        }
        zc_rec_swap(zc_rec(r), zc_rec(c));
        r = c;
        d = d + 1;
    }
    // unreachable: a heap of m < 2^21 records is under 21 levels deep (the
    // old loop's fuel trap)
    rt_fatal(97);
    return 0;
}

// Heap sort of the first m records.
@total @span(inp, n) @pre(m <= ZC_MMAX) fn zc_sort(inp: u64, n: u64, m: u64) -> u64 {
    if m < 2 {
        return 0;
    }
    let h = m / 2;
    let k = 0;
    while k < h fuel ZF_FUEL {
        zc_sift(inp, n, wsub(h, k + 1), m);       // roots h - 1 down to 0 (k < h)
        k = k + 1;
    }
    k = 1;
    while k < m fuel ZF_FUEL {
        let e = m - k;                          // m - 1 down to 1
        zc_rec_swap(zc_rec(0), zc_rec(e));
        zc_sift(inp, n, 0, e);
        k = k + 1;
    }
    return 0;
}

// Records at .. at + c - 1: the c addresses of list p (of the input), list
// number list.
@total @pre(c <= ZC_LMAX && list <= 2) fn zc_put_recs(at: u64, list: u64, p: u64, c: u64) -> u64 {
    let i = 0;
    while i < c fuel ZF_FUEL {
        let q = zc_rec(wadd(at, i));
        store64(q, wadd(wadd(p, wmul(32, i)), 12));
        store64(q + 8, (list << 32) | i);
        i = i + 1;
    }
    return 0;
}

// The closed-loop check after the messenger one: 1 when the lists violate
// it. T11+: any address twice across the three lists. Before: a gateway
// that is an account, or a sequencer that is either (repeats within a list
// are allowed). Sets zc_flg for every entry that repeats an earlier entry
// of its own list (the RoleUpdated events' previous role).
@total @span(inp, n) fn zc_closed_loop(inp: u64, n: u64) -> u64 {
    let aln = zc_aln;
    let gwn = zc_gwn;
    let sqn = zc_sqn;
    let m = aln + gwn + sqn;
    let f = mem_sl(zc_scratch(), ZC_SCR_N, ZC_FLG, m);
    if m > 1048576 {
        hd_zero(f, 1048576);
        hd_zero(f + 1048576, m - 1048576);
    } else {
        hd_zero(f, m);
    }
    zc_put_recs(0, 0, zc_al, aln);
    zc_put_recs(aln, 1, zc_gw, gwn);
    zc_put_recs(aln + gwn, 2, zc_sq, sqn);
    zc_sort(inp, n, m);
    let s = 0;
    let g = 0;                                  // groups: each takes one entry at least
    while s < m && g < ZC_MMAX fuel ZC_MMAX {
        let e = s + 1;
        while e < m fuel ZC_MMAX {
            if hd_eq(mem_sl(inp, n, load64(zc_rec(e)), 20), mem_sl(inp, n, load64(zc_rec(s)), 20), 20) == 0 {
                break;
            }
            e = e + 1;
        }
        if e > s + 1 && gas_tempo >= Fork.T11 {
            return 1;
        }
        let seen = 0;                           // lists present, bit per list
        let j = s;
        while j < e fuel ZC_MMAX {
            let key = load64(zc_rec(j) + 8);
            let list = key >> 32;
            let idx = key & 0xffffffff;
            if list > 2 {
                rt_fatal(97);                   // unreachable: zc_put_recs writes lists 0..2
                return 1;
            }
            if (seen & (1 << list)) != 0 {
                let off = idx;
                if list >= 1 { off = wadd(off, aln); }
                if list == 2 { off = wadd(off, gwn); }
                store8(zc_flg(off), 1);
            }
            seen = seen | (1 << list);
            j = j + 1;
        }
        if (seen & 3) == 3 || ((seen & 4) != 0 && (seen & 3) != 0) {
            return 1;
        }
        s = e;
        g = g + 1;
    }
    return 0;
}

// RoleUpdated(account, prev, next) on the portal.
@total @span(a20, 20) fn zc_ev_role(a20: u64, prev: u64, next: u64) -> u64 {
    zc_t_addr(1, a20);
    np_u64_32(zc_evd(), prev);
    np_u64_32(zc_evd() + 32, next);
    return zc_emit(bufaddr(zc_portalb), ZC_T_ROLE, 2, 64);
}

@total @span(caller20, 20, inp, n) fn zc_create(caller20: u64, inp: u64, n: u64) -> u64 {
    zc_init();
    if n > ZF_MAXN {
        return NP_OOG;                          // unreachable: see ZF_MAXN
    }
    // decode CreateZoneParams
    if np_need(n, 1) == 0 || hd_iszero(np_arg(inp, 0), 24) == 0 {
        return np_rev_empty();
    }
    let toff = np_be(np_arg(inp, 0) + 24, 8);
    if toff > n || 4 + toff + 9 * 32 > n {
        return np_rev_empty();
    }
    let to = 4 + toff;                          // the tuple's offset in the input
    if to > n {
        return np_rev_empty();                  // unreachable: to + 288 <= n
    }
    let tb = mem_sl(inp, n, to, 288);           // its head
    let tok = tb + 12;
    // Value words are checked only from T11 (strict decoding); before it
    // alloy keeps an address's low 20 bytes and a uint8's low byte, and a
    // bool is any nonzero word. Only the normalized values are used below.
    if gas_tempo >= Fork.T11 {
        if hd_iszero(tb, 12) == 0 || hd_iszero(tb + 160, 12) == 0 {
            return np_rev_empty();
        }
        if hd_iszero(tb + 32, 31) == 0 || load8(tb + 63) > 1 || hd_iszero(tb + 64, 31) == 0 || load8(tb + 95) > 1 {
            return np_rev_empty();
        }
        if hd_iszero(tb + 224, 31) == 0 {
            return np_rev_empty();
        }
    }
    let access = hd_iszero(tb + 32, 32) == 0;
    let gateway = hd_iszero(tb + 64, 32) == 0;
    let admin = tb + 172;
    let threshold = load8(tb + 255);
    if zc_list(inp, n, to, 96) == 0 {
        return np_rev_empty();
    }
    zc_al = zc_lp;
    zc_aln = zc_ln;
    if zc_list(inp, n, to, 128) == 0 {
        return np_rev_empty();
    }
    zc_gw = zc_lp;
    zc_gwn = zc_ln;
    if zc_list(inp, n, to, 192) == 0 {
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
    if ro > n - to || to + ro + 32 > n {
        return np_rev_empty();
    }
    if hd_iszero(mem_sl(inp, n, to + ro, 32), 24) == 0 {
        return np_rev_empty();
    }
    let rbo = to + ro + 32;                     // the bytes' offset
    if rbo > n {
        return np_rev_empty();                  // unreachable: checked just above
    }
    let rn0 = np_be(mem_sl(inp, n, to + ro + 24, 8), 8);
    if rn0 > n - rbo {
        return np_rev_empty();
    }
    // sol_data::String before T11: detokenize keeps String::from_utf8_lossy
    // of the bytes (from T11 np_abi_ok has already refused invalid UTF-8).
    zc_ro = rbo;
    zc_rlossy = 0;
    let rn = rn0;
    if np_abi_utf8(mem_sl(inp, n, rbo, rn0), rn0) == 0 {
        rn = ip_lossy(mem_sl(inp, n, rbo, rn0), rn0, zc_lzb(), ZC_LZN);
        zc_rlossy = 1;
    }
    let rlen = rn;
    let r = np_mut();
    if r != NP_OK {
        return r;
    }
    r = np_use(ZF_CREATION_GAS);
    if r != NP_OK {
        return r;
    }
    let a = zc_fa();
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
    r = np_sload(tlg_tip403_registry_acct(), k1, v1);
    if r != NP_OK {
        return r;
    }
    if load8(v1 + 23) == 0 {
        return np_rev(ZF_E_POLICY);
    }
    // validate_closed_loop_config
    if zc_in(inp, n, zc_al, zc_aln, bufaddr(zc_msgb)) {
        return np_rev(ZF_E_LOOP);
    }
    if gas_tempo >= Fork.T11 {
        // has_duplicates_metered: 20 gas per item
        r = np_use(20 * (zc_aln + zc_gwn + zc_sqn));
        if r != NP_OK {
            return r;
        }
    }
    if zc_closed_loop(inp, n) {
        return np_rev(ZF_E_LOOP);
    }
    if hd_iszero(admin, 20) {
        return np_rev(ZF_E_ADMIN);
    }
    // validate_sequencer_set
    let sqn = zc_sqn;
    if sqn == 0 || sqn > 8 || threshold == 0 || threshold > sqn {
        return np_rev(ZF_E_SEQ);
    }
    let i = 0;
    while i < sqn fuel 8 {
        let x = zc_el(inp, n, zc_sq, i);
        if hd_iszero(x, 20) || zc_in(inp, n, zc_sq, i, x) {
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
    let p = bufaddr(zc_portalb);
    hd_zero(p, 32);
    store8(p, 0x5a);
    store8(p + 1, 0xd0);
    hd_put64be(p + 12, zid);
    // token metadata: name 2, symbol 3, currency 4
    i = 0;
    while i < 3 fuel 3 {
        let ks = zc_wd(17);
        np_u64_32(ks, 2 + i);
        zc_sl[i] = zc_load_str(tok, ks, zc_strw(i));
        if zc_r != NP_OK {
            return zc_r;
        }
        i = i + 1;
    }
    let l0 = zc_sl[0];
    let l1 = zc_sl[1];
    let l2 = zc_sl[2];
    if l0 > 31 || l1 > 31 || l2 > 31 {
        return np_rev(ZF_E_META);
    }
    let sw = 96 + (l0 + 31) / 32 * 32 + (l1 + 31) / 32 * 32 + (l2 + 31) / 32 * 32;
    let ev = zc_evd();
    let evt = bufaddr(zc_evtb);
    // token_enablement_hash = keccak(abi.encode(bytes32(0), token, name, symbol, currency))
    hd_zero(ev, 64);
    hd_copy(ev + 44, tok, 20);
    zc_d_strs(64, 160, l0, l1, l2);
    let teh = zc_wd(18);
    keccak256(ev, 160 + sw, teh);
    if zid == 0xffffffff {
        return vc_panic(0x11);                  // zone_id.checked_add(1): UnderOverflow
    }
    // next_zone_id.write(zone_id + 1)
    r = zc_put(a, 0, 28, 4, wadd(zid, 1));
    if r != NP_OK {
        return r;
    }
    // ZonePortalStorage::initialize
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
    r = np_use(wmul(45, gp(GP_CODE_DEPOSIT)));
    if r != NP_OK {
        return r;
    }
    let aw = np_tw(47);
    w_from_be(aw, p, 0, 20);
    let ai = sx_slot(aw);
    sx_warm_acct(ai);
    let cb = sx_halloc(45);
    hd_copy(cb, bufaddr(zc_codeb), 45);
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
    r = zc_store_list(p, k2, one, 32, 0, 1);
    if r != NP_OK {
        return r;
    }
    np_u64_32(k2, 12);
    r = np_store_str(p, k2, zc_rpc(inp, n, rlen), rlen, 1);
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 15, 28, 4, zid);
    if r != NP_OK {
        return r;
    }
    r = zc_put_addr(p, 15, 8, bufaddr(zc_msgb));
    if r != NP_OK {
        return r;
    }
    r = zc_put_addr(p, 16, 12, bufaddr(zc_verb));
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
    r = zc_store_list(p, k2, inp, n, zc_sq, sqn);
    if r != NP_OK {
        return r;
    }
    i = 0;
    while i < sqn fuel 8 {
        r = zc_role(zc_el(inp, n, zc_sq, i), 1);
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
    r = zc_put_addr(p, 23, 12, zc_el(inp, n, zc_sq, 0));
    if r != NP_OK {
        return r;
    }
    r = zc_put(p, 23, 4, 8, 1);
    if r != NP_OK {
        return r;
    }
    let bn = np_number;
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
    if gas_tempo >= Fork.T13 {
        r = zc_put(p, 28, 23, 1, 1);
        if r != NP_OK {
            return r;
        }
    }
    i = 0;
    while i < zc_gwn fuel ZF_FUEL {
        r = zc_role(zc_el(inp, n, zc_gw, i), 3);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    i = 0;
    while i < zc_aln fuel ZF_FUEL {
        r = zc_role(zc_el(inp, n, zc_al, i), 2);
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
    r = zc_store_list(a, k2, inp, n, zc_sq, sqn);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 3);
    hd_zero(v2, 32);
    store8(v2 + 31, threshold);
    hd_copy(v2 + 11, bufaddr(zc_verb), 20);
    r = np_sstore(a, k2, v2);
    if r != NP_OK {
        return r;
    }
    vc_slot(k2, kz, 4);
    r = np_store_str(a, k2, zc_rpc(inp, n, rlen), rlen, 1);
    if r != NP_OK {
        return r;
    }
    // portal events
    np_u64_32(ev, access);
    np_u64_32(ev + 32, gateway);
    r = zc_emit(p, ZC_T_MODES, 1, 64);
    if r != NP_OK {
        return r;
    }
    np_u64_32(evt + 32, 0);
    np_u64_32(ev, threshold);
    np_u64_32(ev + 32, 64);
    zc_d_list(inp, n, 64, zc_sq, sqn);
    r = zc_emit(p, ZC_T_SEQSET, 2, 96 + 32 * sqn);
    if r != NP_OK {
        return r;
    }
    hd_zero(evt + 32, 32);
    zc_t_addr(2, zc_el(inp, n, zc_sq, 0));
    np_u64_32(evt + 96, 1);
    np_u64_32(ev, bn);
    r = zc_emit(p, ZC_T_LEADER, 4, 32);
    if r != NP_OK {
        return r;
    }
    // previous roles: a repeat of an earlier entry of the same list (the
    // closed-loop check rules out an address in both lists)
    i = 0;
    while i < zc_gwn fuel ZF_FUEL {
        r = zc_ev_role(zc_el(inp, n, zc_gw, i), 3 * load8(zc_flg(wadd(zc_aln, i))), 3);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    i = 0;
    while i < zc_aln fuel ZF_FUEL {
        r = zc_ev_role(zc_el(inp, n, zc_al, i), 2 * load8(zc_flg(i)), 2);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    zc_t_addr(1, tok);
    zc_d_strs(0, 96, l0, l1, l2);
    r = zc_emit(p, ZC_T_TOKEN, 2, 96 + sw);
    if r != NP_OK {
        return r;
    }
    // ZoneCreated(zoneId, portal, initialToken, accessMode, gatewayMode,
    // admin, sequencers, threshold, verifier)
    np_u64_32(evt + 32, zid);
    zc_t_addr(2, p);
    hd_zero(ev, 12);
    hd_copy(ev + 12, tok, 20);
    np_u64_32(ev + 32, access);
    np_u64_32(ev + 64, gateway);
    hd_zero(ev + 96, 12);
    hd_copy(ev + 108, admin, 20);
    np_u64_32(ev + 128, 224);
    np_u64_32(ev + 160, threshold);
    hd_zero(ev + 192, 12);
    hd_copy(ev + 204, bufaddr(zc_verb), 20);
    zc_d_list(inp, n, 224, zc_sq, sqn);
    r = zc_emit(a, ZC_T_CREATED, 3, 256 + 32 * sqn);
    if r != NP_OK {
        return r;
    }
    let npo1 = np_o();
    np_u64_32(npo1, zid);
    hd_zero(npo1 + 32, 12);
    hd_copy(npo1 + 44, p, 20);
    np_out_len = 64;
    return NP_OK;
}

// createZone's rpcUrl as its stored bytes (l of them): in the input at
// zc_ro, or from_utf8_lossy's in zc_lzb (before T11).
@total @span(inp, n, return, l) fn zc_rpc(inp: u64, n: u64, l: u64) -> u64 {
    if zc_rlossy != 0 {
        return mem_sl(zc_lzb(), ZC_LZN, 0, l);
    }
    return mem_sl(inp, n, zc_ro, l);
}

@legacy;
