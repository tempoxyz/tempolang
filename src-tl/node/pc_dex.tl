// node pc_dex.tl: the StablecoinDEX precompile (0xdec0...) at the node level
// (lane node2, child "dex"; storage context and metering in node/pc.tl).
// Reference: tempoxyz/tempo crates/precompiles/src/stablecoin_dex/
// {mod.rs, dispatch.rs, orderbook.rs, order/{mod,storage}.rs} and
// storage_credits/mod.rs (with_budget, track_minted_credits). The spec is the
// code: every storage read and write below is the one the reference makes, in
// its order, since each costs gas (SLOAD 100 / +2000 cold, SSTORE per gas.tl,
// TLOAD / TSTORE 100, LOG 375 + 375 * topics + 8 * bytes).
//
// Layout (#[contract] StablecoinDEX): books 0, orders 1, balances 2,
// next_order_id 3, book_keys 4 (Vec<B256>), dex_storage_credits 5.
// Orderbook (Storable): base +0, quote +1, bids +2, asks +3,
// {best_bid_tick i16 @0, best_ask_tick i16 @2, book_id u32 @4} +4,
// bid_bitmap +5, ask_bitmap +6. TickLevel: {head u128 @0, tail u128 @16} +0,
// total_liquidity +1 (T12+: links only). Order records (order/storage.rs):
//   Legacy (6 slots): order_id | maker | book_key | {is_bid @0, tick @1,
//     amount @3} | {remaining @0, prev @16} | {next @0, is_flip @16, flip @17}
//   V1 (T8+, 4): {maker @0, meta @20, tick @21, flip @23, version @31} |
//     {amount @0, remaining @16} | {prev @0, next @16} | book_key
//   V2 (T8+, 3): V1 slot 0 with book_index u32 @25, no book_key slot.
// Packed offsets count from the low-order end (Solidity packing); a packed
// field write is SLOAD + SSTORE; struct stores from T4 skip the preload.
// Mapping keys: address 20 bytes, u128 16 bytes, i16 2 bytes (to_be_bytes,
// zero-padded, not sign-extended), B256 32 bytes.
//
// Ticks are held biased: tb = tick + 32768 (i16::MIN = 0, i16::MAX = 65535),
// so the stored two's-complement u16 is tb ^ 0x8000 and price = 67232 + tb.
// Amounts are 256-bit words (word.tl w_*, little-endian limbs); order IDs are
// u64 (an ID or link above 2^64 answers NP_UNS).

const DX_BOOKS = 0;
const DX_ORDERS = 1;
const DX_BAL = 2;
const DX_NEXT = 3;
const DX_KEYS = 4;
const DX_CREDS = 5;

const DX_MIN_TB = 30768;      // MIN_TICK -2000
const DX_MAX_TB = 34768;      // MAX_TICK 2000
const DX_HEAP = 4194304;

// Errors (tempo-contracts precompiles/stablecoin_dex.rs).
const DXE_UNAUTHORIZED = 0x82b42900;
const DXE_PAIR_NONE = 0xc5fc4bf4;
const DXE_PAIR_EXISTS = 0xc9bb25eb;
const DXE_ORDER_NONE = 0x5dcaf2d7;
const DXE_IDENTICAL = 0x5c6d7b73;
const DXE_INVALID_TOKEN = 0xc1ab6dc1;
const DXE_TICK_OOB = 0xb549f7dd;
const DXE_INVALID_TICK = 0xce8ef7fc;
const DXE_INVALID_FLIP = 0xf88aeb80;
const DXE_INSUF_BAL = 0xf4d678b8;
const DXE_INSUF_LIQ = 0xbb55fd27;
const DXE_INSUF_OUT = 0xbb2875c3;
const DXE_MAX_IN = 0xde9d3c88;
const DXE_BELOW_MIN = 0x46628371;
const DXE_INVALID_BASE = 0x0e442a4a;
const DXE_NOT_STALE = 0x68496923;
const DXE_INDEX_SET = 0x1918c05d;
const DXE_INVALID_CURRENCY = 0xf5993428;   // TIP20Error::InvalidCurrency
const DXE_TIP20_INVALID_TOKEN = 0xc1ab6dc1;

var dx_inited: u64;
var dx_a: u64;            // DEX address (20 bytes)
var dx_pusd: u64;         // pathUSD 0x20c0...0 (20 bytes)
var dx_heap: u64;
var dx_hp: u64;
var dx_panic: u64;        // 1 when the current revert is a Panic (a system error)
var dx_t_filled: u64;
var dx_t_placed: u64;
var dx_t_flipped: u64;
var dx_t_flipfail: u64;
var dx_t_cancel: u64;
var dx_t_pair: u64;
var dx_u: u64;            // u64 result of the last dx_* getter
var dx_has: u64;          // bool result
var dx_nt: u64;           // next_initialized_tick result (biased)
var dx_ncalls: [u64; 64];

@once fn dx_init() -> u64 {
    if dx_inited == 1 {
        return 0;
    }
    dx_inited = 1;
    dx_a = np_c20(0xdec00000);
    dx_pusd = np_c20(0x20c00000);
    dx_heap = mmap(DX_HEAP);
    dx_s_fill = arena_alloc(32);
    dx_s_acc = arena_alloc(32);
    dx_s_next = arena_alloc(32);
    dx_route = mmap(40 * DX_RCAP);
    dx_pbuf = mmap(128 * DX_PCAP);
    dx_cd = mmap(40 * DX_CD_CAP);
    dx_cd_ix = mmap(16 * DX_CD_CAP);
    dx_t_filled = np_c32(0x16c08f8f2c17b3c8, 0x879b3e3cf5efdbdc, 0xdfdbd0fcb3890f9d, 0x3086f470cd601ddd);
    dx_t_placed = np_c32(0xc200d837816d02c5, 0xee9bf081cba1a32a, 0xb1482de7a738b41c, 0x0b357186b0b998cd);
    dx_t_flipped = np_c32(0x37a42d10bbce3e94, 0xe109a6a44e4479f0, 0xee45dd6ecc6ca902, 0x168ea58e01ba32fe);
    dx_t_flipfail = np_c32(0x51fbc4e39b03172a, 0xdeae05359178834e, 0xaf629c3fd6a8a081, 0xdaa4bd36885c0dad);
    dx_t_cancel = np_c32(0x06ff08ed6b6987bb, 0x7df963009d8b54dc, 0x03988f4e465c0099, 0x24929bb010fe03e7);
    dx_t_pair = np_c32(0xaff90cfc97c741e6, 0xd1ffffa62656c16a, 0x763f41dc773055d7, 0xb0c36950a823babf);
    return 0;
}

// Bump allocation of zeroed scratch for one call (dx_hp resets per call;
// loops release with dx_hp = mark).
@trusted("bump allocation inside dx_heap; halts (exit 93) past DX_HEAP") @span(return, n) fn dx_alloc(n: u64) -> u64 {
    if dx_hp + n + 64 > DX_HEAP {
        exit(93);
    }
    let p = dx_heap + dx_hp;
    dx_hp = dx_hp + (n + 7) / 8 * 8;
    hd_zero(p, n);
    return p;
}

@total @span(return, 32) fn dx_w() -> u64 {
    return dx_alloc(32);
}

// ---- results ----------------------------------------------------------------

@total fn dx_rev(sel: u64) -> u64 {
    dx_panic = 0;
    return np_rev(sel);
}

// Error with one 32-byte argument word (BE at p).
@span(p, 32) fn dx_rev1(sel: u64, p: u64) -> u64 {
    np_rev(sel);
    hd_copy(np_o() + 4, p, 32);
    np_out_len = 36;
    dx_panic = 0;
    return NP_REV;
}

// TempoPrecompileError::under_overflow(): Panic(0x11), a system error.
@total fn dx_overflow() -> u64 {
    np_rev(0x4e487b71);
    let o = np_o();
    hd_zero(o + 4, 32);
    store8(o + 35, 0x11);
    np_out_len = 36;
    dx_panic = 1;
    return NP_REV;
}

// TickOutOfBounds(int16 tick): the tick sign-extended.
@total fn dx_rev_tick(sel: u64, tb: u64) -> u64 {
    let p = dx_alloc(32);
    if tb < 32768 {
        let i = 0;
        while i < 30 fuel 30 {
            store8(p + i, 255);
            i = i + 1;
        }
    }
    let v = tb ^ 0x8000;
    store8(p + 30, (v >> 8) & 255);
    store8(p + 31, v & 255);
    return dx_rev1(sel, p);
}

// ---- slots ------------------------------------------------------------------

// out32 = in32 + i (big-endian).
@total @span(out32, 32, in32, 32) fn dx_add(out32: u64, in32: u64, i: u64) -> u64 {
    hd_copy(out32, in32, 32);
    let c = i;
    let j = 0;                          // byte k = 31 - j, from the low end
    while j < 32 && c > 0 fuel 32 {
        let k = 31 - j;
        let s = load8(out32 + k) + (c & 255);
        store8(out32 + k, s & 255);
        c = (c >> 8) + (s >> 8);
        j = j + 1;
    }
    return 0;
}

// 32-byte BE word of a u64.
@span(return, 32) @total fn dx_k64(v: u64) -> u64 {
    let p = dx_alloc(32);
    hd_put64be(p + 24, v);
    return p;
}

// 2-byte i16 key (biased tb) as a 32-byte zero-padded word.
@span(return, 32) @total fn dx_k16(tb: u64) -> u64 {
    let p = dx_alloc(32);
    let v = tb ^ 0x8000;
    store8(p + 30, (v >> 8) & 255);
    store8(p + 31, v & 255);
    return p;
}

// balances[user][token] slot.
@span(return, 32) fn dx_bal_slot(user20: u64, tok20: u64) -> u64 {
    let k1 = dx_alloc(32);
    hd_map(k1, user20, 20, DX_BAL);
    let k = dx_alloc(32);
    hd_map2(k, tok20, 20, k1);
    return k;
}

// ---- packed fields of a 32-byte BE slot value v ----------------------------

@total @span(v, 32) @pre(n <= 8 && off <= 31) fn dx_fget(v: u64, off: u64, n: u64) -> u64 {
    let e = 32 - off;
    if n > e {
        return 0;
    }
    let start = e - n;
    let value = 0;
    let i = 0;
    while i < n fuel 8 {
        let p = start + i;
        if p >= 32 {
            return 0; // redundant slot bound, explicit for the byte-load proof
        }
        value = (value << 8) | load8(v + p);
        i = i + 1;
    }
    return value;
}

@span(v, 32) @pre(n <= 8 && off <= 31) fn dx_fset(v: u64, off: u64, n: u64, x: u64) -> u64 {
    let e = 32 - off;
    if n > e {
        return 0;                        // unreachable: every field fits its slot
    }
    let p = e;
    let y = x;
    while p > e - n fuel 8 {
        p = p - 1;
        store8(v + p, y & 255);         // byte e - 1 - i takes bits 8i..8i+7
        y = y >> 8;
    }
    return 0;
}

// u128 field into word w; 1 when it fits.
@total @pre(off <= 16 && n <= 16) fn dx_fget_w(w: u64, v: u64, off: u64, n: u64) -> u64 {
    w_from_be(w, v, 32 - off - n, n);
    return 0;
}

// Low n bytes of word w into the field.
@span(v, 32) @pre(off <= 16 && n <= 16) fn dx_fset_w(v: u64, off: u64, n: u64, w: u64) -> u64 {
    let t = dx_alloc(32);
    w_to_be(t, 0, w);
    hd_copy(v + (32 - off - n), t + (32 - n), n);
    return 0;
}

// u128 field as u64 id into dx_u; NP_UNS above 2^64 (unreachable: order
// ids count up from 1, one per order, so ids and links stay far below it).
@span(v, 32) @pre(off <= 16) @total fn dx_fget_id(v: u64, off: u64) -> u64 {
    if hd_iszero(v + (16 - off), 8) == 0 {
        return np_uns(40);   // unreachable: order ids stay below 2^64
    }
    dx_u = np_be(v + (24 - off), 8);
    return NP_OK;
}

@total @span(w, 32) fn dx_fits128(w: u64) -> u64 {
    return load64(w + 16) == 0 && load64(w + 24) == 0;
}

// ---- metered storage of the DEX ----------------------------------------------

fn dx_sload(k: u64, v: u64) -> u64 {
    return np_sload(dx_a, k, v);
}

fn dx_sstore(k: u64, v: u64) -> u64 {
    return np_sstore(dx_a, k, v);
}

// A struct's packed slot group store: before T4 the group is loaded first.
fn dx_sstore_group(k: u64, v: u64) -> u64 {
    if gas_tempo < Fork.T4 {
        let t = dx_alloc(32);
        let r = dx_sload(k, t);
        if r != NP_OK {
            return r;
        }
    }
    return dx_sstore(k, v);
}

// Packed field write (Slot::new_at_loc): SLOAD, insert, SSTORE.
@pre(off <= 16 && n <= 16) fn dx_fwrite(k: u64, off: u64, n: u64, w: u64) -> u64 {
    let v = dx_alloc(32);
    let r = dx_sload(k, v);
    if r != NP_OK {
        return r;
    }
    dx_fset_w(v, off, n, w);
    return dx_sstore(k, v);
}

@pre(n <= 8 && off <= 31) fn dx_fwrite64(k: u64, off: u64, n: u64, x: u64) -> u64 {
    let v = dx_alloc(32);
    let r = dx_sload(k, v);
    if r != NP_OK {
        return r;
    }
    dx_fset(v, off, n, x);
    return dx_sstore(k, v);
}

// ---- TIP-20 reads ---------------------------------------------------------

// quote_token (slot 6) of tok into out20.
fn dx_quote_of(tok20: u64, out20: u64) -> u64 {
    let k = dx_k64(6);
    let v = dx_alloc(32);
    let r = np_sload(tok20, k, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(out20, v + 12, 20);
    return NP_OK;
}

// check_not_paused.
fn dx_not_paused(tok20: Tip20Addr) -> u64 {
    let r = np_t20_paused(tok20);
    if r != NP_OK {
        return r;
    }
    if np_flag {
        return dx_rev(E_PAUSED);
    }
    return NP_OK;
}

// ensure_transfer_authorized(from, to) on tok (TIP-1015 directional, T2+).
fn dx_authorized(tok20: u64, from20: u64, to20: u64) -> u64 {
    let r = tlg_tip403_registry_do_token_policy_id(tok20);
    if r != NP_OK {
        return r;
    }
    let pid = tlg_tip403_registry_rd_view_out;
    r = tlg_tip403_registry_do_is_authorized_as(pid, from20, np_auth_role(NP_ROLE_SENDER));
    if r != NP_OK {
        return r;
    }
    let s = tlg_tip403_registry_rd_auth_out;
    if gas_tempo >= Fork.T2 && s == 0 {
        return dx_rev(E_POLICY_FORBIDS);
    }
    r = tlg_tip403_registry_do_is_authorized_as(pid, to20, np_auth_role(NP_ROLE_RECIPIENT));
    if r != NP_OK {
        return r;
    }
    if s == 0 || tlg_tip403_registry_rd_auth_out == 0 {
        return dx_rev(E_POLICY_FORBIDS);
    }
    return NP_OK;
}

// TIP20 currency() == "USD" (validate_usd_currency): the whole string, every
// chunk of a long one metered (pc_tip20.tl np_t20_is_usd).
fn dx_usd(tok20: Tip20Addr) -> u64 {
    let r = np_t20_is_usd(tok20);
    if r != NP_OK {
        if r == NP_REV {
            dx_panic = 1;                    // only Panic(0x11): a length past u32::MAX
        }
        return r;
    }
    if np_flag == 1 {
        return NP_OK;
    }
    return dx_rev(DXE_INVALID_CURRENCY);
}

// ---- books ------------------------------------------------------------------
// Book record bk: +0 base (20), +32 quote (20), +64 best_bid tb, +72 best_ask
// tb, +80 book_id, +96 key (32), +128 base slot (32).

@span(key32, 32, return, 160) @total fn dx_book_new(key32: u64) -> u64 {
    let bk = dx_alloc(160);
    hd_copy(bk + 96, key32, 32);
    hd_map(bk + 128, key32, 32, DX_BOOKS);
    return bk;
}

@span(bk, 160, return, 32) @total fn dx_bslot(bk: u64, i: u64) -> u64 {
    let k = dx_alloc(32);
    dx_add(k, bk + 128, i);
    return k;
}

// self.books[key].read(): base, quote, the tick slot.
@span(bk, 160) fn dx_book_read(bk: u64) -> u64 {
    let v = dx_alloc(32);
    let r = dx_sload(dx_bslot(bk, 0), v);
    if r != NP_OK {
        return r;
    }
    hd_copy(bk, v + 12, 20);
    r = dx_sload(dx_bslot(bk, 1), v);
    if r != NP_OK {
        return r;
    }
    hd_copy(bk + 32, v + 12, 20);
    r = dx_sload(dx_bslot(bk, 4), v);
    if r != NP_OK {
        return r;
    }
    store64(bk + 64, dx_fget(v, 0, 2) ^ 0x8000);
    store64(bk + 72, dx_fget(v, 2, 2) ^ 0x8000);
    store64(bk + 80, dx_fget(v, 4, 4));
    return NP_OK;
}

@total @span(bk, 20) fn dx_book_init(bk: u64) -> u64 {
    return hd_iszero(bk, 20) == 0;
}

// books[key].best_bid_tick / best_ask_tick .write(tb) (packed: RMW).
@span(bk, 160) fn dx_best_write(bk: u64, is_bid: u64, tb: u64) -> u64 {
    let off = 2;
    if is_bid {
        off = 0;
    }
    return dx_fwrite64(dx_bslot(bk, 4), off, 2, tb ^ 0x8000);
}

// book key = keccak(base || quote) into out32.
fn dx_book_key(out32: u64, base20: u64, quote20: u64) -> u64 {
    let b = dx_alloc(40);
    hd_copy(b, base20, 20);
    hd_copy(b + 20, quote20, 20);
    keccak256(b, 40, out32);
    return 0;
}

// ---- tick levels --------------------------------------------------------------
// Level record lv: +0 head, +8 tail, +32 total_liquidity (word).

@span(bk, 160, return, 32) @total fn dx_lvl_slot(bk: u64, tb: u64, is_bid: u64) -> u64 {
    let side = 3;
    if is_bid {
        side = 2;
    }
    let k = dx_alloc(32);
    hd_map2(k, dx_k16(tb), 32, dx_bslot(bk, side));
    return k;
}

@span(lv, 64, bk, 160) fn dx_lvl_read(lv: u64, bk: u64, tb: u64, is_bid: u64) -> u64 {
    let k = dx_lvl_slot(bk, tb, is_bid);
    let v = dx_alloc(32);
    let r = dx_sload(k, v);
    if r != NP_OK {
        return r;
    }
    r = dx_fget_id(v, 0);
    if r != NP_OK {
        return r;
    }
    store64(lv, dx_u);
    r = dx_fget_id(v, 16);
    if r != NP_OK {
        return r;
    }
    store64(lv + 8, dx_u);
    w_zero(lv + 32);
    if gas_tempo < Fork.T12 {
        let k1 = dx_alloc(32);
        dx_add(k1, k, 1);
        r = dx_sload(k1, v);
        if r != NP_OK {
            return r;
        }
        dx_fget_w(lv + 32, v, 0, 16);
    }
    return NP_OK;
}

@span(lv, 64, bk, 160) fn dx_lvl_write(lv: u64, bk: u64, tb: u64, is_bid: u64) -> u64 {
    let k = dx_lvl_slot(bk, tb, is_bid);
    let v = dx_alloc(32);
    let a = dx_w();
    w_set64(a, load64(lv));
    dx_fset_w(v, 0, 16, a);
    w_set64(a, load64(lv + 8));
    dx_fset_w(v, 16, 16, a);
    let r = dx_sstore_group(k, v);
    if r != NP_OK {
        return r;
    }
    if gas_tempo < Fork.T12 {
        let k1 = dx_alloc(32);
        dx_add(k1, k, 1);
        let v1 = dx_alloc(32);
        dx_fset_w(v1, 0, 16, lv + 32);
        return dx_sstore_group(k1, v1);
    }
    return NP_OK;
}

@span(bk, 160) fn dx_lvl_delete(bk: u64, tb: u64, is_bid: u64) -> u64 {
    let k = dx_lvl_slot(bk, tb, is_bid);
    let z = dx_alloc(32);
    let r = dx_sstore(k, z);
    if r != NP_OK {
        return r;
    }
    if gas_tempo < Fork.T12 {
        let k1 = dx_alloc(32);
        dx_add(k1, k, 1);
        return dx_sstore(k1, z);
    }
    return NP_OK;
}

// ---- tick bitmaps -----------------------------------------------------------------

// bitmap word slot of word index wib (biased: tick >> 8 = wib - 128).
@span(bk, 160, return, 32) fn dx_bm_slot(bk: u64, wib: u64, is_bid: u64) -> u64 {
    let side = 6;
    if is_bid {
        side = 5;
    }
    let key = dx_alloc(32);
    let v = (wib + 0xff80) & 0xffff;
    store8(key + 30, (v >> 8) & 255);
    store8(key + 31, v & 255);
    let k = dx_alloc(32);
    hd_map2(k, key, 32, dx_bslot(bk, side));
    return k;
}

@total @span(v, 32) @pre(b < 256) fn dx_bit(v: u64, b: u64) -> u64 {
    return (load8(v + (31 - b / 8)) >> (b % 8)) & 1;
}

// set_tick_bit / delete_tick_bit (calc_tick_word_idx bounds-checks the tick).
@span(bk, 160) fn dx_bit_write(bk: u64, tb: u64, is_bid: u64, set: u64) -> u64 {
    if tb < DX_MIN_TB || tb > DX_MAX_TB {
        return dx_rev(DXE_INVALID_TICK);
    }
    let k = dx_bm_slot(bk, tb >> 8, is_bid);
    let v = dx_alloc(32);
    let r = dx_sload(k, v);
    if r != NP_OK {
        return r;
    }
    let b = tb & 255;
    let p = v + 31 - b / 8;
    let m = 1 << (b % 8);
    if set {
        store8(p, load8(p) | m);
    } else {
        store8(p, load8(p) & (255 ^ m));
    }
    return dx_sstore(k, v);
}

// next_initialized_tick(tb, is_bid) -> dx_nt, dx_has.
@span(bk, 160) fn dx_next_tick(bk: u64, tb: u64, is_bid: u64) -> u64 {
    let v = dx_alloc(32);
    dx_has = 0;
    if is_bid {
        if tb <= DX_MIN_TB {
            dx_nt = DX_MIN_TB;
            return NP_OK;
        }
        let nt = tb - 1;
        let it = 0;
        while it < 300 fuel 300 {
            let wib = nt >> 8;
            if wib < (DX_MIN_TB >> 8) {
                dx_nt = nt;
                return NP_OK;
            }
            let r = dx_sload(dx_bm_slot(bk, wib, 1), v);
            if r != NP_OK {
                return r;
            }
            let b = nt & 255;
            let found = 0;
            let hb = 0;
            let i = 0;
            while i <= b fuel 256 {
                let bb = b - i;
                if dx_bit(v, bb) {
                    hb = bb;
                    found = 1;
                    i = b + 1;
                } else {
                    i = i + 1;
                }
            }
            if found {
                dx_nt = (wib << 8) | hb;
                dx_has = dx_nt >= DX_MIN_TB;
                return NP_OK;
            }
            if wib - 1 < (DX_MIN_TB >> 8) {
                dx_nt = ((wib - 1) << 8) | 255;
                return NP_OK;
            }
            nt = ((wib - 1) << 8) | 255;
            it = it + 1;
        }
        return np_uns(41);               // unreachable: 16 bitmap words span the ticks
    }
    if tb >= DX_MAX_TB {
        dx_nt = DX_MAX_TB;
        return NP_OK;
    }
    let nt2 = tb + 1;
    let it2 = 0;
    while it2 < 300 fuel 300 {
        let wib2 = nt2 >> 8;
        if wib2 > (DX_MAX_TB >> 8) {
            dx_nt = nt2;
            return NP_OK;
        }
        let r2 = dx_sload(dx_bm_slot(bk, wib2, 0), v);
        if r2 != NP_OK {
            return r2;
        }
        let b2 = nt2 & 255;
        let j = b2;
        while j < 256 fuel 256 {
            if dx_bit(v, j) {
                dx_nt = (wib2 << 8) | j;
                dx_has = dx_nt <= DX_MAX_TB;
                return NP_OK;
            }
            j = j + 1;
        }
        if wib2 + 1 > (DX_MAX_TB >> 8) {
            dx_nt = (wib2 + 1) << 8;
            return NP_OK;
        }
        nt2 = (wib2 + 1) << 8;
        it2 = it2 + 1;
    }
    return np_uns(41);                   // unreachable: 16 bitmap words span the ticks
}


// ---- orders -----------------------------------------------------------------
// Order record o: +0 id, +8 is_bid, +16 tick tb, +24 is_flip, +32 flip tb,
// +40 version, +48 book_index, +64 maker (20), +96 book_key (32), +128 amount
// (word), +160 remaining (word), +192 prev, +200 next.

@total @span(return, 224) fn dx_order_new() -> u64 {
    return dx_alloc(224);
}

// dx_bigk: a big-endian order id word above 2^64 (cancel, getOrder,
// cancelStaleOrder of an id no order can have) used instead of id.
var dx_bigk: u64;

@span(return, 32) fn dx_oslot(id: u64) -> u64 {
    let k = dx_alloc(32);
    if dx_bigk != 0 {
        hd_map(k, dx_bigk, 32, DX_ORDERS);
        return k;
    }
    hd_map(k, dx_k64(id), 32, DX_ORDERS);
    return k;
}

// An order op on an id above 2^64: its slots read as an empty order, so the
// op reverts (OrderDoesNotExist) after the same reads; anything else is
// not modelled.
fn dx_big_id_op(sel: u64, caller20: u64, a0: u64) -> u64 {
    let kb = dx_alloc(32);
    w_to_be(kb, 0, a0);
    dx_bigk = kb;
    let r = NP_OK;
    if sel == 0x81649d06 {
        r = dx_cancel(caller20, 0);
    } else if sel == 0x117d4128 {
        r = dx_view_order(0);
    } else {
        r = dx_cancel_stale(0);
    }
    dx_bigk = 0;
    if r == NP_OK {
        return np_uns(40);   // unreachable: order ids stay below 2^64
    }
    return r;
}

@span(base, 32, return, 32) @total fn dx_oslot_i(base: u64, i: u64) -> u64 {
    let k = dx_alloc(32);
    dx_add(k, base, i);
    return k;
}

// OrderHandler::version_and_slot: T8+ loads slot 0 (into v) and decodes the
// version byte (offset 31) into dx_u; before T8 Legacy without a load.
@span(v, 32) fn dx_oversion(base: u64, v: u64) -> u64 {
    hd_zero(v, 32);
    if gas_tempo < Fork.T8 {
        dx_u = 0;
        return NP_OK;
    }
    let r = dx_sload(base, v);
    if r != NP_OK {
        return r;
    }
    dx_u = load8(v);
    if dx_u > 2 {
        return np_uns(42);               // Fatal; unreachable: only the DEX writes versions 0-2
    }
    return NP_OK;
}

// read_in_book (bk32 known) or read (bk32 = 0: a V2 record resolves its book
// key from book_keys[index]).
@span(o, 224) fn dx_oread(o: u64, id: u64, bk32: u64) -> u64 {
    let base = dx_oslot(id);
    let v = dx_alloc(32);
    let r = dx_oversion(base, v);
    if r != NP_OK {
        return r;
    }
    let ver = dx_u;
    store64(o, id);
    store64(o + 40, ver);
    if ver == 0 {
        // LegacyOrder: 6 slots; order_id is the stored one (a dangling link
        // of a corrupted moderato book reads as order 0, maker 0).
        r = dx_sload(base, v);
        if r != NP_OK {
            return r;
        }
        r = dx_fget_id(v, 0);
        if r != NP_OK {
            return r;
        }
        store64(o, dx_u);
        r = dx_sload(dx_oslot_i(base, 1), v);
        if r != NP_OK {
            return r;
        }
        hd_copy(o + 64, v + 12, 20);
        r = dx_sload(dx_oslot_i(base, 2), o + 96);
        if r != NP_OK {
            return r;
        }
        r = dx_sload(dx_oslot_i(base, 3), v);
        if r != NP_OK {
            return r;
        }
        store64(o + 8, dx_fget(v, 0, 1) != 0);
        store64(o + 16, dx_fget(v, 1, 2) ^ 0x8000);
        dx_fget_w(o + 128, v, 3, 16);
        r = dx_sload(dx_oslot_i(base, 4), v);
        if r != NP_OK {
            return r;
        }
        dx_fget_w(o + 160, v, 0, 16);
        r = dx_fget_id(v, 16);
        if r != NP_OK {
            return r;
        }
        store64(o + 192, dx_u);
        r = dx_sload(dx_oslot_i(base, 5), v);
        if r != NP_OK {
            return r;
        }
        r = dx_fget_id(v, 0);
        if r != NP_OK {
            return r;
        }
        store64(o + 200, dx_u);
        store64(o + 24, dx_fget(v, 16, 1) != 0);
        store64(o + 32, dx_fget(v, 17, 2) ^ 0x8000);
        return NP_OK;
    }
    // V1 / V2: slot 0 is loaded again by the struct load.
    r = dx_sload(base, v);
    if r != NP_OK {
        return r;
    }
    hd_copy(o + 64, v + 12, 20);
    let meta = dx_fget(v, 20, 1);
    store64(o + 8, meta & 1);
    store64(o + 24, (meta >> 1) & 1);
    store64(o + 16, dx_fget(v, 21, 2) ^ 0x8000);
    store64(o + 32, dx_fget(v, 23, 2) ^ 0x8000);
    store64(o + 48, dx_fget(v, 25, 4));
    r = dx_sload(dx_oslot_i(base, 1), v);
    if r != NP_OK {
        return r;
    }
    dx_fget_w(o + 128, v, 0, 16);
    dx_fget_w(o + 160, v, 16, 16);
    r = dx_sload(dx_oslot_i(base, 2), v);
    if r != NP_OK {
        return r;
    }
    r = dx_fget_id(v, 0);
    if r != NP_OK {
        return r;
    }
    store64(o + 192, dx_u);
    r = dx_fget_id(v, 16);
    if r != NP_OK {
        return r;
    }
    store64(o + 200, dx_u);
    if ver == 1 {
        return dx_sload(dx_oslot_i(base, 3), o + 96);
    }
    if bk32 != 0 {
        hd_copy(o + 96, bk32, 32);
        return NP_OK;
    }
    return dx_key_for_index(load64(o + 48), o + 96);
}

// book_key_for_index(index) into out32: book_keys.at(index) (len, element).
fn dx_key_for_index(index: u64, out32: u64) -> u64 {
    let k = dx_k64(DX_KEYS);
    let v = dx_alloc(32);
    let r = dx_sload(k, v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 || index >= np_be(v + 24, 8) {
        return dx_rev(DXE_PAIR_NONE);
    }
    let d = dx_alloc(32);
    keccak256(k, 32, d);
    return dx_sload(dx_oslot_i(d, index), out32);
}

// Field location of remaining (f 0), prev (f 1), next (f 2) by version:
// slot offset into dx_u, byte offset into dx_has.
@total fn dx_oloc(ver: u64, f: u64) -> u64 {
    if ver == 0 {
        if f == 0 {
            dx_u = 4;
            dx_has = 0;
        } else if f == 1 {
            dx_u = 4;
            dx_has = 16;
        } else {
            dx_u = 5;
            dx_has = 0;
        }
        return 0;
    }
    if f == 0 {
        dx_u = 1;
        dx_has = 16;
    } else if f == 1 {
        dx_u = 2;
        dx_has = 0;
    } else {
        dx_u = 2;
        dx_has = 16;
    }
    return 0;
}

// orders[id].remaining()/prev()/next() ?.write(w): version (T8+) then RMW.
fn dx_ofield_write(id: u64, f: u64, w: u64) -> u64 {
    let base = dx_oslot(id);
    let v = dx_alloc(32);
    let r = dx_oversion(base, v);
    if r != NP_OK {
        return r;
    }
    dx_oloc(dx_u, f);
    let off = dx_has & 16;                   // dx_oloc sets 0 or 16
    return dx_fwrite(dx_oslot_i(base, dx_u), off, 16, w);
}

fn dx_ofield_write64(id: u64, f: u64, x: u64) -> u64 {
    let w = dx_w();
    w_set64(w, x);
    return dx_ofield_write(id, f, w);
}

// orders[id].maker() into out20.
fn dx_omaker(id: u64, out20: u64) -> u64 {
    let base = dx_oslot(id);
    let v = dx_alloc(32);
    let r = dx_oversion(base, v);
    if r != NP_OK {
        return r;
    }
    if dx_u != 0 {
        hd_copy(out20, v + 12, 20);
        return NP_OK;
    }
    r = dx_sload(dx_oslot_i(base, 1), v);
    if r != NP_OK {
        return r;
    }
    hd_copy(out20, v + 12, 20);
    return NP_OK;
}

@total fn dx_oslots(ver: u64) -> u64 {
    if ver == 0 {
        return 6;
    }
    if ver == 1 {
        return 4;
    }
    return 3;
}

// write_in_book(order, book_id): before T8 the legacy struct store; T8+ a V2
// record (book id set) or V1, clearing the legacy tail when slot 0 was set.
@span(o, 224) fn dx_owrite(o: u64, book_id: u64) -> u64 {
    let id = load64(o);
    let base = dx_oslot(id);
    let a = dx_w();
    if gas_tempo < Fork.T8 {
        let v0 = dx_k64(id);
        let r0 = dx_sstore_group(base, v0);
        if r0 != NP_OK {
            return r0;
        }
        let v1 = dx_alloc(32);
        hd_copy(v1 + 12, o + 64, 20);
        r0 = dx_sstore_group(dx_oslot_i(base, 1), v1);
        if r0 != NP_OK {
            return r0;
        }
        r0 = dx_sstore(dx_oslot_i(base, 2), o + 96);
        if r0 != NP_OK {
            return r0;
        }
        let v3 = dx_alloc(32);
        dx_fset(v3, 0, 1, load64(o + 8));
        dx_fset(v3, 1, 2, load64(o + 16) ^ 0x8000);
        dx_fset_w(v3, 3, 16, o + 128);
        r0 = dx_sstore_group(dx_oslot_i(base, 3), v3);
        if r0 != NP_OK {
            return r0;
        }
        let v4 = dx_alloc(32);
        dx_fset_w(v4, 0, 16, o + 160);
        w_set64(a, load64(o + 192));
        dx_fset_w(v4, 16, 16, a);
        r0 = dx_sstore_group(dx_oslot_i(base, 4), v4);
        if r0 != NP_OK {
            return r0;
        }
        let v5 = dx_alloc(32);
        w_set64(a, load64(o + 200));
        dx_fset_w(v5, 0, 16, a);
        dx_fset(v5, 16, 1, load64(o + 24));
        dx_fset(v5, 17, 2, load64(o + 32) ^ 0x8000);
        return dx_sstore_group(dx_oslot_i(base, 5), v5);
    }
    let old = dx_alloc(32);
    let r = dx_oversion(base, old);
    if r != NP_OK {
        return r;
    }
    let old_slots = dx_oslots(dx_u);
    let s0 = dx_alloc(32);
    hd_copy(s0 + 12, o + 64, 20);
    dx_fset(s0, 20, 1, load64(o + 8) | (load64(o + 24) << 1));
    dx_fset(s0, 21, 2, load64(o + 16) ^ 0x8000);
    dx_fset(s0, 23, 2, load64(o + 32) ^ 0x8000);
    let new_slots = 4;
    if book_id != 0 {
        dx_fset(s0, 25, 4, book_id - 1);
        dx_fset(s0, 31, 1, 2);
        new_slots = 3;
    } else {
        dx_fset(s0, 31, 1, 1);
    }
    r = dx_sstore(base, s0);
    if r != NP_OK {
        return r;
    }
    let s1 = dx_alloc(32);
    dx_fset_w(s1, 0, 16, o + 128);
    dx_fset_w(s1, 16, 16, o + 160);
    r = dx_sstore(dx_oslot_i(base, 1), s1);
    if r != NP_OK {
        return r;
    }
    let s2 = dx_alloc(32);
    w_set64(a, load64(o + 192));
    dx_fset_w(s2, 0, 16, a);
    w_set64(a, load64(o + 200));
    dx_fset_w(s2, 16, 16, a);
    r = dx_sstore(dx_oslot_i(base, 2), s2);
    if r != NP_OK {
        return r;
    }
    if new_slots == 4 {
        r = dx_sstore(dx_oslot_i(base, 3), o + 96);
        if r != NP_OK {
            return r;
        }
    }
    if hd_iszero(old, 32) == 0 {
        let z = dx_alloc(32);
        let i = new_slots;
        while i < old_slots fuel 8 {
            r = dx_sstore(dx_oslot_i(base, i), z);
            if r != NP_OK {
                return r;
            }
            i = i + 1;
        }
    }
    return NP_OK;
}

// orders[id].delete(): every slot of the record's version.
fn dx_odelete(id: u64) -> u64 {
    let base = dx_oslot(id);
    let v = dx_alloc(32);
    let r = dx_oversion(base, v);
    if r != NP_OK {
        return r;
    }
    let n = dx_oslots(dx_u);
    let z = dx_alloc(32);
    let i = 0;
    while i < n fuel 8 {
        r = dx_sstore(dx_oslot_i(base, i), z);
        if r != NP_OK {
            return r;
        }
        i = i + 1;
    }
    return NP_OK;
}

// ---- balances -------------------------------------------------------------------

fn dx_bal_read(w: u64, user20: u64, tok20: u64) -> u64 {
    let v = dx_alloc(32);
    let r = dx_sload(dx_bal_slot(user20, tok20), v);
    if r != NP_OK {
        return r;
    }
    w_from_be(w, v, 0, 32);
    if dx_fits128(w) == 0 {
        return dx_overflow();
    }
    return NP_OK;
}

fn dx_bal_write(user20: u64, tok20: u64, w: u64) -> u64 {
    let v = dx_alloc(32);
    w_to_be(v, 0, w);
    return dx_sstore(dx_bal_slot(user20, tok20), v);
}

fn dx_bal_inc(user20: u64, tok20: u64, w: u64) -> u64 {
    let c = dx_w();
    let r = dx_bal_read(c, user20, tok20);
    if r != NP_OK {
        return r;
    }
    w_add(c, c, w);
    if dx_fits128(c) == 0 {
        return dx_overflow();
    }
    return dx_bal_write(user20, tok20, c);
}

fn dx_bal_sub(user20: u64, tok20: u64, w: u64) -> u64 {
    let c = dx_w();
    let r = dx_bal_read(c, user20, tok20);
    if r != NP_OK {
        return r;
    }
    if w_lt(c, w) {
        return dx_overflow();
    }
    w_sub(c, c, w);
    return dx_bal_write(user20, tok20, c);
}

// ---- TIP-1060 storage credits (storage_credits/mod.rs) ---------------------------

// preserve_storage_credits(DEX): set_mode(Preserve).
fn dx_preserve() -> u64 {
    let ms = np_mut();                       // every caller is a mutate() entry
    if ms != NP_OK {
        return ms;
    }
    if gas_tempo < Fork.T7 {
        return NP_OK;
    }
    return tlg_storage_credits_do_end_budget(dx_a);
}

// with_budget(DEX, limit, f) around f = dx_owrite(o, id) (op 0) or a write of
// dex_storage_credits[user] = val (op 1). Delta (after - before) into dx_u as
// a signed value: dx_has = 1 when negative, dx_u its magnitude.
var dx_wb_user: u64;
var dx_wb_val: u64;

fn dx_wb_f(op: u64, o: u64, id: u64) -> u64 {
    if op == 0 {
        return dx_owrite(o, id);
    }
    let v = dx_k64(dx_wb_val);
    return dx_sstore(dx_cslot(dx_wb_user), v);
}

fn dx_with_budget(limit: u64, op: u64, o: u64, id: u64) -> u64 {
    let r = 0;
    if limit != 0 {
        r = tlg_storage_credits_do_set_budget(dx_a, limit);
        if r != NP_OK {
            return r;
        }
    }
    r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    let before = tlg_storage_credits_rd_credits;
    let fr = dx_wb_f(op, o, id);
    if fr == NP_OOG || fr == NP_UNS {
        return fr;
    }
    if limit == 0 && fr != NP_OK {
        return fr;
    }
    r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    let after = tlg_storage_credits_rd_credits;
    if limit != 0 {
        r = tlg_storage_credits_do_end_budget(dx_a);
        if r != NP_OK {
            return r;
        }
    }
    if fr != NP_OK {
        return fr;
    }
    if after < before {
        dx_has = 1;
        dx_u = before - after;
    } else {
        dx_has = 0;
        dx_u = after - before;
    }
    return NP_OK;
}

@span(return, 32) fn dx_cslot(user20: u64) -> u64 {
    let k = dx_alloc(32);
    hd_map(k, user20, 20, DX_CREDS);
    return k;
}

// credit_dex_storage_slots(user, slots).
fn dx_credit_slots(user20: u64, slots: u64) -> u64 {
    if slots == 0 || gas_tempo < Fork.T7 {
        return NP_OK;
    }
    let v = dx_alloc(32);
    let r = dx_sload(dx_cslot(user20), v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 {
        return dx_overflow();
    }
    let cur = np_be(v + 24, 8);
    let upd = wadd(cur, slots);
    if upd < cur {
        upd = 0xffffffffffffffff;
    }
    if cur != 0 {
        return dx_sstore(dx_cslot(user20), dx_k64(upd));
    }
    dx_wb_user = user20;
    dx_wb_val = upd;
    r = dx_with_budget(1, 1, 0, 0);
    if r != NP_OK {
        return r;
    }
    if dx_has == 0 || dx_u != 1 {
        return np_uns(44);               // Fatal; unreachable: a delete mints, re-creation spends 1
    }
    return NP_OK;
}

// track_minted_credits(DEX, delete order) -> minted into dx_u (0 before T7).
fn dx_delete_tracked(id: u64) -> u64 {
    if gas_tempo < Fork.T7 {
        dx_u = 0;
        return dx_odelete(id);
    }
    let r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    let before = tlg_storage_credits_rd_credits;
    r = dx_odelete(id);
    if r != NP_OK {
        return r;
    }
    r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    if tlg_storage_credits_rd_credits < before {
        return np_uns(44);   // Fatal; unreachable: clearing slots only mints credits
    }
    dx_u = tlg_storage_credits_rd_credits - before;
    return NP_OK;
}

// write_order_spending_dex_storage_credits(order, id).
@span(o, 224) fn dx_owrite_spending(o: u64, book_id: u64) -> u64 {
    let user = o + 64;
    let v = dx_alloc(32);
    let r = dx_sload(dx_cslot(user), v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 {
        return dx_overflow();
    }
    let uc = np_be(v + 24, 8);
    if uc == 0 {
        return dx_owrite(o, book_id);
    }
    r = dx_sstore(dx_cslot(user), dx_alloc(32));
    if r != NP_OK {
        return r;
    }
    r = dx_with_budget(uc, 0, o, book_id);
    if r != NP_OK {
        return r;
    }
    let spent = 0;
    if dx_has {
        spent = dx_u;
    }
    let left = 0;
    if uc > spent {
        left = uc - spent;
    }
    return dx_credit_slots(user, left);
}

// StorageCreditDeltas (an unbounded BTreeMap in the reference): every
// (maker, slots) add is appended; the flush sorts them by address, sums each
// maker's slots (saturating) and credits makers in address order. Every add
// follows an order delete or unlink (cold reads, 2100+ gas each) under a
// 30M per-tx cap, so a swap makes fewer than DX_CD_CAP adds.
const DX_CD_CAP = 65536;
@capacity(DX_CD_CAP, full) var dx_cd_n: u64;
var dx_cd: u64;           // DX_CD_CAP entries of 40 bytes: maker (32), slots
var dx_cd_ix: u64;        // 2 * DX_CD_CAP indices (merge sort)

@must fn dx_cd_add(maker20: u64, slots: u64) -> u64 {
    if slots == 0 {
        return NP_OK;
    }
    if dx_cd_n == DX_CD_CAP {
        return np_uns(45);                      // unreachable: see above
    }
    let e = dx_cd + 40 * dx_cd_n;
    hd_zero(e, 40);
    hd_copy(e, maker20, 20);
    store64(e + 32, slots);
    dx_cd_n = dx_cd_n + 1;
    return NP_OK;
}

@total @span(a, 20, b, 20) fn dx_addr_lt(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 20 fuel 20 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            return x < y;
        }
        i = i + 1;
    }
    return 0;
}

fn dx_cd_flush() -> u64 {
    let n = dx_cd_n;
    let a = dx_cd_ix;
    let b = dx_cd_ix + 8 * DX_CD_CAP;
    let i = 0;
    while i < n fuel DX_CD_CAP {
        store64(a + 8 * i, i);
        i = i + 1;
    }
    // bottom-up merge sort of the indices by maker address
    let w = 1;
    while w < n fuel 20 {
        let lo = 0;
        while lo < n fuel DX_CD_CAP {
            let mid = lo + w;
            if mid > n {
                mid = n;
            }
            let hi = lo + 2 * w;
            if hi > n {
                hi = n;
            }
            let x = lo;
            let y = mid;
            let k = lo;
            while k < hi fuel DX_CD_CAP {
                let takex = 0;
                if x < mid {
                    takex = 1;
                    if y < hi && dx_addr_lt(dx_cd + 40 * load64(a + 8 * y), dx_cd + 40 * load64(a + 8 * x)) {
                        takex = 0;
                    }
                }
                if takex {
                    store64(b + 8 * k, load64(a + 8 * x));
                    x = x + 1;
                } else {
                    store64(b + 8 * k, load64(a + 8 * y));
                    y = y + 1;
                }
                k = k + 1;
            }
            lo = hi;
        }
        let t = a;
        a = b;
        b = t;
        w = 2 * w;
    }
    let k2 = 0;
    while k2 < n fuel DX_CD_CAP {
        let e = dx_cd + 40 * load64(a + 8 * k2);
        let s = load64(e + 32);
        let j = k2 + 1;
        while j < n fuel DX_CD_CAP {
            let e2 = dx_cd + 40 * load64(a + 8 * j);
            if hd_eq(e2, e, 20) == 0 {
                break;
            }
            let s2 = s + load64(e2 + 32);
            if s2 < s {
                s2 = 0xffffffffffffffff;
            }
            s = s2;
            j = j + 1;
        }
        let mark = dx_hp;
        let r = dx_credit_slots(e, s);
        if r != NP_OK {
            return r;
        }
        dx_hp = mark;
        k2 = j;
    }
    dx_cd_n = 0;
    return NP_OK;
}


// ---- price math (orderbook.rs) -------------------------------------------------

// ---- gen0 price binding begin ----
// Node binding of examples/precompiles/dex_price_kernel.tl through genuine gen0 output.
// No handwritten arithmetic twin, expected values, witness or fallback.
// The generated price core is linked as node/pc_lg_dex_price_kernel.tl.
var dx_price_args: [u8; 128];
var dx_price_state: [u8; 128];

// All four model cells are private scalar scratch, not protocol storage.
@total @span(d, 32) fn tlg_dex_price_kernel_get(d: u64, s: u64, k0: u64, k1: u64) -> u64 {
    if s > 3 { exit(94); }
    return lr_copy(d, bufaddr(dx_price_state) + 32 * s);
}

@total @span(v, 32) fn tlg_dex_price_kernel_put(s: u64, k0: u64, k1: u64, v: u64) -> u64 {
    if s > 3 { exit(94); }
    return lr_copy(bufaddr(dx_price_state) + 32 * s, v);
}

fn dx_price_convert(out: u64, amount: u64, tick: u64, direction: u64, up: u64) -> u64 {
    // EXACT old TL0 checked addition, not wadd and not a truncated word.
    // Overflow traps before caller output is written, as both old helpers.
    // All real node callers pass biased u16 ticks; raw u64 tests still
    // retain the original checked-overflow behavior.
    let price = 67232 + tick;
    let a = bufaddr(dx_price_args);
    // Snapshot every input byte BEFORE the first output byte is written:
    // out==amount and either direction of partial overlap are supported.
    lr_copy(a, amount);
    lr_set(a + 32, price, 0, 0, 0);
    lr_set(a + 64, direction != 0, 0, 0, 0);
    lr_set(a + 96, up != 0, 0, 0, 0);
    // Neither LR_FAULT nor any other nonzero status may look like fits=false.
    if tlg_dex_price_kernel_convert(a) != 0 { exit(95); }
    let b = bufaddr(dx_price_state);
    // Full 32-byte LE write, including fits=false. Not numeric P_rd / BE ABI.
    lr_copy(out, b + 32 * tlg_dex_price_kernel_S_output);
    return load64(b + 32 * tlg_dex_price_kernel_S_fits);
}

fn dx_b2q(out: u64, base: u64, tb: u64, up: u64) -> u64 {
    return dx_price_convert(out, base, tb, 0, up);
}

fn dx_q2b(out: u64, q: u64, tb: u64, up: u64) -> u64 {
    return dx_price_convert(out, q, tb, 1, up);
}

// Only get/put request checked span validation; conversion stays legacy.
// Their checked spans are validated by the production check0 builds.
// ---- gen0 price binding end ----

@total fn dx_wmin(out: u64, a: u64, b: u64) -> u64 {
    if w_lt(a, b) {
        w_copy(out, a);
    } else {
        w_copy(out, b);
    }
    return 0;
}

// Step results.
var dx_s_fill: u64;
var dx_s_acc: u64;
var dx_s_next: u64;

// taker_output(fill, tb, is_bid) into out; 0 on overflow.
fn dx_taker_out(out: u64, fill: u64, tb: u64, is_bid: u64) -> u64 {
    if is_bid {
        return dx_b2q(out, fill, tb, 0);
    }
    w_copy(out, fill);
    return 1;
}

// step_exact_in(amount_in, order, is_bid); 0 on overflow (None).
@span(o, 224) fn dx_step_in(amount: u64, o: u64, is_bid: u64) -> u64 {
    let rem = o + 160;
    let tb = load64(o + 16);
    if is_bid {
        dx_wmin(dx_s_fill, amount, rem);
        if w_gt(amount, rem) {
            w_sub(dx_s_next, amount, rem);
        } else {
            w_zero(dx_s_next);
        }
    } else {
        let bo = dx_w();
        if dx_q2b(bo, amount, tb, 0) == 0 {
            return 0;
        }
        w_zero(dx_s_next);
        if w_gt(bo, rem) {
            let qn = dx_w();
            if dx_b2q(qn, rem, tb, 1) == 0 {
                return 0;
            }
            if w_lt(amount, qn) {
                return 0;
            }
            w_sub(dx_s_next, amount, qn);
        }
        dx_wmin(dx_s_fill, bo, rem);
    }
    return dx_taker_out(dx_s_acc, dx_s_fill, tb, load64(o + 8));
}

// step_exact_out(amount_out, order, is_bid); 0 on overflow.
@span(o, 224) fn dx_step_out(amount: u64, o: u64, is_bid: u64) -> u64 {
    let rem = o + 160;
    let tb = load64(o + 16);
    let demand = dx_w();
    if is_bid {
        if dx_q2b(demand, amount, tb, 1) == 0 {
            return 0;
        }
        dx_wmin(dx_s_fill, demand, rem);
        w_copy(dx_s_acc, dx_s_fill);
    } else {
        dx_wmin(dx_s_fill, amount, rem);
        if dx_b2q(dx_s_acc, dx_s_fill, tb, 1) == 0 {
            return 0;
        }
        w_copy(demand, amount);
    }
    w_zero(dx_s_next);
    if w_gt(demand, rem) {
        let got = dx_w();
        if dx_taker_out(got, rem, tb, load64(o + 8)) == 0 {
            return 0;
        }
        if w_lt(amount, got) {
            return 0;
        }
        w_sub(dx_s_next, amount, got);
    }
    return 1;
}

// ---- events -------------------------------------------------------------------------

@total @span(p, 32) fn dx_topic_id(p: u64, id: u64) -> u64 {
    hd_zero(p, 32);
    hd_put64be(p + 24, id);
    return 0;
}

@total @span(p, 32, a20, 20) fn dx_topic_addr(p: u64, a20: u64) -> u64 {
    hd_zero(p, 32);
    hd_copy(p + 12, a20, 20);
    return 0;
}

// int16 as a sign-extended ABI word.
@total @span(p, 32) fn dx_word_tick(p: u64, tb: u64) -> u64 {
    if tb < 32768 {
        let i = 0;
        while i < 30 fuel 30 {
            store8(p + i, 255);
            i = i + 1;
        }
    } else {
        hd_zero(p, 30);
    }
    let v = tb ^ 0x8000;
    store8(p + 30, (v >> 8) & 255);
    store8(p + 31, v & 255);
    return 0;
}

@total @span(p, 32) fn dx_word_bool(p: u64, b: u64) -> u64 {
    hd_zero(p, 32);
    store8(p + 31, b != 0);
    return 0;
}

// OrderFilled(orderId indexed, maker indexed, taker indexed, amountFilled, partialFill).
fn dx_ev_filled(id: u64, maker20: u64, taker20: u64, amt: u64, partial: u64) -> u64 {
    let t = dx_alloc(128);
    hd_copy(t, dx_t_filled, 32);
    dx_topic_id(t + 32, id);
    dx_topic_addr(t + 64, maker20);
    dx_topic_addr(t + 96, taker20);
    let d = dx_alloc(64);
    w_to_be(d, 0, amt);
    dx_word_bool(d + 32, partial);
    return np_emit(dx_a, 4, t, d, 64);
}

// OrderPlaced(orderId, maker, token indexed; amount, isBid, tick, isFlipOrder, flipTick).
fn dx_ev_placed(id: u64, maker20: u64, tok20: u64, amt: u64, is_bid: u64, tb: u64, is_flip: u64, ftb: u64) -> u64 {
    let t = dx_alloc(128);
    hd_copy(t, dx_t_placed, 32);
    dx_topic_id(t + 32, id);
    dx_topic_addr(t + 64, maker20);
    dx_topic_addr(t + 96, tok20);
    let d = dx_alloc(160);
    w_to_be(d, 0, amt);
    dx_word_bool(d + 32, is_bid);
    dx_word_tick(d + 64, tb);
    dx_word_bool(d + 96, is_flip);
    dx_word_tick(d + 128, ftb);
    return np_emit(dx_a, 4, t, d, 160);
}

// OrderFlipped(orderId, maker, token indexed; amount, isBid, tick, flipTick).
@span(o, 224) fn dx_ev_flipped(o: u64, tok20: u64) -> u64 {
    let t = dx_alloc(128);
    hd_copy(t, dx_t_flipped, 32);
    dx_topic_id(t + 32, load64(o));
    dx_topic_addr(t + 64, o + 64);
    dx_topic_addr(t + 96, tok20);
    let d = dx_alloc(128);
    w_to_be(d, 0, o + 128);
    dx_word_bool(d + 32, load64(o + 8));
    dx_word_tick(d + 64, load64(o + 16));
    dx_word_tick(d + 96, load64(o + 32));
    return np_emit(dx_a, 4, t, d, 128);
}

// FlipFailed(orderId indexed, maker indexed; bytes4 reason).
fn dx_ev_flipfail(id: u64, maker20: u64, sel: u64) -> u64 {
    let t = dx_alloc(96);
    hd_copy(t, dx_t_flipfail, 32);
    dx_topic_id(t + 32, id);
    dx_topic_addr(t + 64, maker20);
    let d = dx_alloc(32);
    store8(d, (sel >> 24) & 255);
    store8(d + 1, (sel >> 16) & 255);
    store8(d + 2, (sel >> 8) & 255);
    store8(d + 3, sel & 255);
    return np_emit(dx_a, 3, t, d, 32);
}

fn dx_ev_cancelled(id: u64) -> u64 {
    let t = dx_alloc(64);
    hd_copy(t, dx_t_cancel, 32);
    dx_topic_id(t + 32, id);
    return np_emit(dx_a, 2, t, t, 0);
}

fn dx_ev_pair(key32: u64, base20: u64, quote20: u64) -> u64 {
    let t = dx_alloc(128);
    hd_copy(t, dx_t_pair, 32);
    hd_copy(t + 32, key32, 32);
    dx_topic_addr(t + 64, base20);
    dx_topic_addr(t + 96, quote20);
    return np_emit(dx_a, 4, t, t, 0);
}

// ---- TIP-20 movements through the token precompile ---------------------------------

// TIP20Token::transfer(DEX -> to, amount). TIP20Token::from_address rejects a
// token without the TIP-20 prefix (InvalidToken) before any storage access.
fn dx_transfer(tok20: u64, to20: u64, amt: u64) -> u64 {
    if np_is_tip20(tok20) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let r = np_t20_transfer(tok20, dx_a, 0, to20, amt, 0, 0);
    dx_panic = 0;
    return r;
}

// transfer_from(token, sender, amount) into the DEX: T5+ system_transfer_from
// (implicit approval list), before transfer_from with the DEX as spender.
fn dx_transfer_from(tok20: u64, from20: u64, amt: u64) -> u64 {
    if np_is_tip20(tok20) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let r = 0;
    if gas_tempo >= Fork.T5 {
        r = np_t20_transfer(tok20, from20, 0, dx_a, amt, 0, 0);
    } else {
        r = np_t20_transfer(tok20, from20, dx_a, dx_a, amt, 0, 0);
    }
    dx_panic = 0;
    return r;
}

// decrement_balance_or_transfer_from(sender, token, amount, check_pause).
fn dx_debit(sender20: u64, tok20: u64, amt: u64, check_pause: u64) -> u64 {
    if np_is_tip20(tok20) == 0 {                 // TIP20Token::from_address(token)?
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let r = dx_authorized(tok20, sender20, dx_a);
    if r != NP_OK {
        return r;
    }
    let ub = dx_w();
    r = dx_bal_read(ub, sender20, tok20);
    if r != NP_OK {
        return r;
    }
    if w_lt(ub, amt) == 0 {
        if check_pause && gas_tempo >= Fork.T4 {
            r = dx_not_paused(tok20);
            if r != NP_OK {
                return r;
            }
        }
        return dx_bal_sub(sender20, tok20, amt);
    }
    let rest = dx_w();
    w_sub(rest, amt, ub);
    r = dx_transfer_from(tok20, sender20, rest);
    if r != NP_OK {
        return r;
    }
    return dx_bal_write(sender20, tok20, dx_alloc(32));
}

// ---- commit / place ------------------------------------------------------------------

// commit_order_to_book(order, charge_credits).
@span(o, 224) fn dx_commit(o: u64, charge: u64) -> u64 {
    let bk = dx_book_new(o + 96);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let book_id = load64(bk + 80);
    let tb = load64(o + 16);
    let is_bid = load64(o + 8);
    let lv = dx_alloc(64);
    r = dx_lvl_read(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    let id = load64(o);
    let prev_tail = load64(lv + 8);
    if prev_tail == 0 {
        store64(lv, id);
        store64(lv + 8, id);
        r = dx_bit_write(bk, tb, is_bid, 1);
        if r != NP_OK {
            return r;
        }
        if is_bid {
            if tb > load64(bk + 64) {
                r = dx_best_write(bk, 1, tb);
            }
        } else if tb < load64(bk + 72) {
            r = dx_best_write(bk, 0, tb);
        }
        if r != NP_OK {
            return r;
        }
    } else {
        if gas_tempo >= Fork.T8 {
            r = dx_ofield_write64(prev_tail, 2, id);
        } else {
            let po = dx_order_new();
            r = dx_oread(po, prev_tail, o + 96);
            if r != NP_OK {
                return r;
            }
            store64(po + 200, id);
            r = dx_owrite(po, book_id);
        }
        if r != NP_OK {
            return r;
        }
        store64(o + 192, prev_tail);
        store64(lv + 8, id);
    }
    if gas_tempo < Fork.T12 {
        w_add(lv + 32, lv + 32, o + 160);
        if dx_fits128(lv + 32) == 0 {
            return dx_overflow();
        }
    }
    r = dx_lvl_write(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    if charge && gas_tempo >= Fork.T7 {
        return dx_owrite_spending(o, book_id);
    }
    if charge == 0 && gas_tempo >= Fork.T8 {
        r = dx_rewrite_tracked(o, book_id);
        if r != NP_OK {
            return r;
        }
        return dx_credit_slots(o + 64, dx_u);
    }
    return dx_owrite(o, book_id);
}

// rewrite_order: track_minted_credits(DEX, write_in_book) -> dx_u.
@span(o, 224) fn dx_rewrite_tracked(o: u64, book_id: u64) -> u64 {
    let r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    let before = tlg_storage_credits_rd_credits;
    r = dx_owrite(o, book_id);
    if r != NP_OK {
        return r;
    }
    r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    if tlg_storage_credits_rd_credits < before {
        return np_uns(44);   // Fatal; unreachable: clearing slots only mints credits
    }
    dx_u = tlg_storage_credits_rd_credits - before;
    return NP_OK;
}

// next_order_id() (at least 1) into dx_u.
fn dx_next_id() -> u64 {
    let v = dx_alloc(32);
    let r = dx_sload(dx_k64(DX_NEXT), v);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(v, 24) == 0 {
        return np_uns(40);   // unreachable: order ids stay below 2^64
    }
    dx_u = np_be(v + 24, 8);
    if dx_u == 0 {
        dx_u = 1;
    }
    return NP_OK;
}

fn dx_set_next_id(x: u64) -> u64 {
    return dx_sstore(dx_k64(DX_NEXT), dx_k64(x));
}

// Escrow of an order: token into esc20, amount into esc, other token into non20.
// Bids escrow quote (base_to_quote rounded up), asks base.
fn dx_escrow(esc20: u64, esc: u64, non20: u64, is_bid: u64, amt: u64, tb: u64, base20: u64, quote20: u64) -> u64 {
    if is_bid {
        if dx_b2q(esc, amt, tb, 1) == 0 {
            return dx_rev(DXE_INSUF_BAL);
        }
        hd_copy(esc20, quote20, 20);
        hd_copy(non20, base20, 20);
    } else {
        w_copy(esc, amt);
        hd_copy(esc20, base20, 20);
        hd_copy(non20, quote20, 20);
    }
    return NP_OK;
}

@total fn dx_min_order() -> u64 {
    let m = dx_w();
    w_set64(m, 100000000);
    return m;
}

// place / place_flip (flip: is_flip; ibo: internal_balance_only). Order id into dx_u.
fn dx_place(sender20: u64, tok20: u64, amt: u64, is_bid: u64, tb: u64, is_flip: u64, ftb: u64, ibo: u64) -> u64 {
    if np_is_tip20(tok20) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let quote = dx_alloc(32);
    let r = dx_quote_of(tok20, quote);
    if r != NP_OK {
        return r;
    }
    let key = dx_alloc(32);
    dx_book_key(key, tok20, quote);
    let snap = jr_n;
    r = dx_place_inner(sender20, tok20, quote, key, amt, is_bid, tb, is_flip, ftb, ibo);
    if r != NP_OK && is_flip {
        jr_revert(snap);
    }
    return r;
}

fn dx_place_inner(sender20: u64, tok20: u64, quote: u64, key: u64, amt: u64, is_bid: u64, tb: u64, is_flip: u64, ftb: u64, ibo: u64) -> u64 {
    let bk = dx_book_new(key);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    if dx_book_init(bk) == 0 {
        r = dx_create_pair(tok20);
        if r != NP_OK {
            return r;
        }
    }
    if tb < DX_MIN_TB || tb > DX_MAX_TB {
        return dx_rev_tick(DXE_TICK_OOB, tb);
    }
    if (tb - DX_MIN_TB) % 10 != 0 {
        return dx_rev(DXE_INVALID_TICK);
    }
    if is_flip {
        if ftb < DX_MIN_TB || ftb > DX_MAX_TB {
            return dx_rev_tick(DXE_TICK_OOB, ftb);
        }
        if (ftb - DX_MIN_TB) % 10 != 0 {
            return dx_rev(DXE_INVALID_FLIP);
        }
        if (ftb == tb && gas_tempo < Fork.T5) || (is_bid && ftb < tb) || (is_bid == 0 && ftb > tb) {
            return dx_rev(DXE_INVALID_FLIP);
        }
    }
    if w_lt(amt, dx_min_order()) {
        let p = dx_alloc(32);
        w_to_be(p, 0, amt);
        return dx_rev1(DXE_BELOW_MIN, p);
    }
    let esc20 = dx_alloc(32);
    let non20 = dx_alloc(32);
    let esc = dx_w();
    r = dx_escrow(esc20, esc, non20, is_bid, amt, tb, tok20, quote);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(non20) == 0 {                 // TIP20Token::from_address(non_escrow_token)?
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    r = dx_authorized(non20, dx_a, sender20);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= Fork.T4 {
        r = dx_not_paused(non20);
        if r != NP_OK {
            return r;
        }
    }
    if ibo {
        if np_is_tip20(esc20) == 0 {             // TIP20Token::from_address(escrow_token)?
            return dx_rev(E_INVALID_TOKEN_T20);
        }
        r = dx_authorized(esc20, sender20, dx_a);
        if r != NP_OK {
            return r;
        }
        if gas_tempo >= Fork.T4 {
            r = dx_not_paused(esc20);
            if r != NP_OK {
                return r;
            }
        }
        let ub = dx_w();
        r = dx_bal_read(ub, sender20, esc20);
        if r != NP_OK {
            return r;
        }
        if w_lt(ub, esc) {
            return dx_rev(DXE_INSUF_BAL);
        }
        r = dx_bal_sub(sender20, esc20, esc);
    } else {
        r = dx_debit(sender20, esc20, esc, 1);
    }
    if r != NP_OK {
        return r;
    }
    r = dx_next_id();
    if r != NP_OK {
        return r;
    }
    let id = dx_u;
    if id == 0xffffffffffffffff {
        return np_uns(40);               // unreachable: order ids stay below 2^64
    }
    if is_flip && gas_tempo >= Fork.T1C {
        r = dx_set_next_id(id + 1);
    } else {
        r = dx_next_id();
        if r != NP_OK {
            return r;
        }
        let id2 = dx_u;
        if id2 == 0xffffffffffffffff {
            return np_uns(40);           // unreachable: order ids stay below 2^64
        }
        r = dx_set_next_id(id2 + 1);
    }
    if r != NP_OK {
        return r;
    }
    let o = dx_order_new();
    store64(o, id);
    hd_copy(o + 64, sender20, 20);
    hd_copy(o + 96, key, 32);
    store64(o + 8, is_bid);
    store64(o + 16, tb);
    w_copy(o + 128, amt);
    w_copy(o + 160, amt);
    store64(o + 24, is_flip);
    if is_flip {
        store64(o + 32, ftb);
    } else {
        store64(o + 32, 32768);
    }
    r = dx_commit(o, 1);
    if r != NP_OK {
        return r;
    }
    r = dx_ev_placed(id, sender20, tok20, amt, is_bid, tb, is_flip, load64(o + 32));
    if r != NP_OK {
        return r;
    }
    dx_u = id;
    return NP_OK;
}

// create_pair(base): book key into dx_key.
var dx_key: u64;

fn dx_create_pair(base20: u64) -> u64 {
    if np_is_tip20(base20) == 0 {
        return dx_rev(DXE_INVALID_BASE);
    }
    let r = np_acct_code(base20);
    if r != NP_OK {
        return r;
    }
    if np_flag == 0 {
        return dx_rev(DXE_INVALID_BASE);
    }
    let quote = dx_alloc(32);
    r = dx_quote_of(base20, quote);
    if r != NP_OK {
        return r;
    }
    r = dx_usd(base20);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(quote) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    r = dx_usd(quote);
    if r != NP_OK {
        return r;
    }
    let key = dx_alloc(32);
    dx_book_key(key, base20, quote);
    let bk = dx_book_new(key);
    r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    if dx_book_init(bk) {
        return dx_rev(DXE_PAIR_EXISTS);
    }
    // book_keys.len() (T8+: the new book's index) then the book struct write.
    let lk = dx_k64(DX_KEYS);
    let lv = dx_alloc(32);
    let book_id = 0;
    if gas_tempo >= Fork.T8 {
        r = dx_sload(lk, lv);
        if r != NP_OK {
            return r;
        }
        let nb = np_be(lv + 24, 8);
        if nb == 0xffffffffffffffff {
            return np_uns(47);           // unreachable: book_keys stays far below 2^64
        }
        book_id = nb + 1;
    }
    let v = dx_alloc(32);
    hd_copy(v + 12, base20, 20);
    r = dx_sstore_group(dx_bslot(bk, 0), v);
    if r != NP_OK {
        return r;
    }
    let v1 = dx_alloc(32);
    hd_copy(v1 + 12, quote, 20);
    r = dx_sstore_group(dx_bslot(bk, 1), v1);
    if r != NP_OK {
        return r;
    }
    let v4 = dx_alloc(32);
    dx_fset(v4, 0, 2, 0x8000);
    dx_fset(v4, 2, 2, 0x7fff);
    dx_fset(v4, 4, 4, book_id);
    r = dx_sstore_group(dx_bslot(bk, 4), v4);
    if r != NP_OK {
        return r;
    }
    // book_keys.push(key): len, element, len + 1.
    r = dx_sload(lk, lv);
    if r != NP_OK {
        return r;
    }
    let n = np_be(lv + 24, 8);
    if n == 0xffffffffffffffff {
        return np_uns(47);               // unreachable: book_keys stays far below 2^64
    }
    let d = dx_alloc(32);
    keccak256(lk, 32, d);
    r = dx_sstore(dx_oslot_i(d, n), key);
    if r != NP_OK {
        return r;
    }
    r = dx_sstore(lk, dx_k64(n + 1));
    if r != NP_OK {
        return r;
    }
    r = dx_ev_pair(key, base20, quote);
    if r != NP_OK {
        return r;
    }
    dx_key = key;
    return NP_OK;
}


const E_INVALID_TOKEN_T20 = 0xc1ab6dc1;

// ---- fills ------------------------------------------------------------------------

// partial_fill_order(order, level, fill, taker).
@span(bk, 160, o, 224, lv, 64) fn dx_partial_fill(bk: u64, o: u64, lv: u64, fill: u64, taker20: u64) -> u64 {
    let b2 = dx_book_new(o + 96);
    let r = dx_book_read(b2);
    if r != NP_OK {
        return r;
    }
    let nr = dx_w();
    w_sub(nr, o + 160, fill);
    r = dx_ofield_write(load64(o), 0, nr);
    if r != NP_OK {
        return r;
    }
    w_copy(o + 160, nr);
    let tb = load64(o + 16);
    let is_bid = load64(o + 8);
    if is_bid {
        r = dx_bal_inc(o + 64, b2, fill);
    } else {
        let q = dx_w();
        if dx_b2q(q, fill, tb, 1) == 0 {
            return dx_overflow();
        }
        r = dx_bal_inc(o + 64, b2 + 32, q);
    }
    if r != NP_OK {
        return r;
    }
    if gas_tempo < Fork.T12 {
        if w_lt(lv + 32, fill) {
            return dx_overflow();
        }
        w_sub(lv + 32, lv + 32, fill);
        r = dx_lvl_write(lv, bk, tb, is_bid);
        if r != NP_OK {
            return r;
        }
    }
    return dx_ev_filled(load64(o), o + 64, taker20, fill, 1);
}

// flip_in_place(order, base, quote) (T5+), in a checkpoint.
@span(o, 224) fn dx_flip_in_place(o: u64, base20: u64, quote20: u64) -> u64 {
    let f = dx_order_new();
    hd_copy(f, o, 224);
    store64(f + 8, load64(o + 8) == 0);
    store64(f + 16, load64(o + 32));
    store64(f + 32, load64(o + 16));
    w_copy(f + 160, o + 128);
    store64(f + 192, 0);
    store64(f + 200, 0);
    store64(f + 24, 1);
    let esc20 = dx_alloc(32);
    let non20 = dx_alloc(32);
    let esc = dx_w();
    let r = dx_escrow(esc20, esc, non20, load64(f + 8), f + 128, load64(f + 16), base20, quote20);
    if r != NP_OK {
        return r;
    }
    let ub = dx_w();
    r = dx_bal_read(ub, f + 64, esc20);
    if r != NP_OK {
        return r;
    }
    if w_lt(ub, esc) {
        return dx_rev(DXE_INSUF_BAL);
    }
    if np_is_tip20(esc20) == 0 {                 // TIP20Token::from_address(escrow_token)?
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    r = dx_not_paused(esc20);
    if r != NP_OK {
        return r;
    }
    r = dx_authorized(esc20, f + 64, dx_a);
    if r != NP_OK {
        return r;
    }
    if np_is_tip20(non20) == 0 {                 // TIP20Token::from_address(non_escrow_token)?
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    r = dx_not_paused(non20);
    if r != NP_OK {
        return r;
    }
    r = dx_authorized(non20, dx_a, f + 64);
    if r != NP_OK {
        return r;
    }
    r = dx_bal_sub(f + 64, esc20, esc);
    if r != NP_OK {
        return r;
    }
    r = dx_commit(f, 0);
    if r != NP_OK {
        return r;
    }
    return dx_ev_flipped(f, base20);
}

// fill_order(deltas, book, order, level, taker): the next order into o and
// level into lv, dx_has = 1 when there is one.
@span(bk, 160, o, 224, lv, 64) fn dx_fill_order(bk: u64, o: u64, lv: u64, taker20: u64) -> u64 {
    let b2 = dx_book_new(bk + 96);
    let r = dx_book_read(b2);
    if r != NP_OK {
        return r;
    }
    let fill = dx_w();
    w_copy(fill, o + 160);
    let tb = load64(o + 16);
    let is_bid = load64(o + 8);
    let id = load64(o);
    if is_bid {
        r = dx_bal_inc(o + 64, b2, fill);
    } else {
        let q = dx_w();
        if dx_b2q(q, fill, tb, 1) == 0 {
            return dx_overflow();
        }
        r = dx_bal_inc(o + 64, b2 + 32, q);
    }
    if r != NP_OK {
        return r;
    }
    r = dx_ev_filled(id, o + 64, taker20, fill, 0);
    if r != NP_OK {
        return r;
    }
    let keep = 0;
    if load64(o + 24) {
        let fr = 0;
        if gas_tempo >= Fork.T5 {
            let snap = jr_n;
            fr = dx_flip_in_place(o, b2, b2 + 32);
            if fr != NP_OK {
                jr_revert(snap);
            }
        } else {
            fr = dx_place_inner_flip(o, b2, b2 + 32);
        }
        // system errors propagate only from T1A: before it the internal
        // place_flip's OutOfGas is swallowed like a business error (its
        // checkpoint reverted; the failed charge spent nothing, as
        // deduct_gas) and the fill goes on
        if fr == NP_UNS || (fr == NP_OOG && gas_tempo >= Fork.T1A) {
            return fr;
        }
        if fr != NP_OK {
            if dx_panic && gas_tempo >= Fork.T1A {
                return fr;
            }
            if gas_tempo >= Fork.T5 {
                let sel = 0;
                if np_out_len >= 4 {
                    sel = np_be(np_o(), 4);
                }
                if dx_panic {
                    sel = 0x4e487b71;
                }
                r = dx_ev_flipfail(id, o + 64, sel);
                if r != NP_OK {
                    return r;
                }
            }
        } else if gas_tempo >= Fork.T5 {
            keep = 1;
        }
    }
    if keep == 0 {
        r = dx_delete_tracked(id);
        if r != NP_OK {
            return r;
        }
        r = dx_cd_add(o + 64, dx_u);
        if r != NP_OK {
            return r;
        }
    }
    let next = load64(o + 200);
    if next == 0 {
        r = dx_lvl_delete(bk, tb, is_bid);
        if r != NP_OK {
            return r;
        }
        r = dx_bit_write(bk, tb, is_bid, 0);
        if r != NP_OK {
            return r;
        }
        r = dx_next_tick(bk, tb, is_bid);
        if r != NP_OK {
            return r;
        }
        let nt = dx_nt;
        let has = dx_has;
        let nb = nt;
        if has == 0 {
            if is_bid {
                nb = 0;
            } else {
                nb = 65535;
            }
        }
        r = dx_best_write(bk, is_bid, nb);
        if r != NP_OK {
            return r;
        }
        if has == 0 {
            dx_has = 0;
            return NP_OK;
        }
        r = dx_lvl_read(lv, bk, nt, is_bid);
        if r != NP_OK {
            return r;
        }
        r = dx_oread(o, load64(lv), bk + 96);
        if r != NP_OK {
            return r;
        }
        dx_has = 1;
        return NP_OK;
    }
    store64(lv, next);
    // orders[next].prev().delete() under track_minted_credits.
    let before = 0;
    if gas_tempo >= Fork.T7 {
        r = tlg_storage_credits_read_credits(dx_a);
        if r != NP_OK {
            return r;
        }
        before = tlg_storage_credits_rd_credits;
    }
    r = dx_ofield_write(next, 1, dx_w());
    if r != NP_OK {
        return r;
    }
    let minted = 0;
    if gas_tempo >= Fork.T7 {
        r = tlg_storage_credits_read_credits(dx_a);
        if r != NP_OK {
            return r;
        }
        if tlg_storage_credits_rd_credits < before {
            return np_uns(44);   // Fatal; unreachable: clearing slots only mints credits
        }
        minted = tlg_storage_credits_rd_credits - before;
    }
    if gas_tempo < Fork.T12 {
        if w_lt(lv + 32, fill) {
            return dx_overflow();
        }
        w_sub(lv + 32, lv + 32, fill);
    }
    r = dx_lvl_write(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    r = dx_oread(o, next, bk + 96);
    if r != NP_OK {
        return r;
    }
    r = dx_cd_add(o + 64, minted);
    if r != NP_OK {
        return r;
    }
    dx_has = 1;
    return NP_OK;
}

// Pre-T5 flip: place_flip(maker, base, amount, !is_bid, flip_tick, tick, true).
@span(o, 224) fn dx_place_inner_flip(o: u64, base20: u64, quote20: u64) -> u64 {
    let key = dx_alloc(32);
    // place_flip reads quote_token of the base first (before its checkpoint).
    let q = dx_alloc(32);
    let r = dx_quote_of(base20, q);
    if r != NP_OK {
        return r;
    }
    dx_book_key(key, base20, q);
    let snap = jr_n;
    r = dx_place_inner(o + 64, base20, q, key, o + 128, load64(o + 8) == 0, load64(o + 32), 1, load64(o + 16), 1);
    // place_flip's checkpoint (StorageCtx::checkpoint) is a no-op before
    // T1C: a failure that fill_order swallows keeps the writes made so far
    if r != NP_OK && gas_tempo >= Fork.T1C {
        jr_revert(snap);
    }
    return r;
}

// fill_orders_exact_in / exact_out (walk_resting_orders + settle_fill):
// total into out.
fn dx_fill_walk(out: u64, key32: u64, is_bid: u64, amount: u64, taker20: u64, exact_in: u64) -> u64 {
    let bk = dx_book_new(key32);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let tb = load64(bk + 72);
    if is_bid {
        tb = load64(bk + 64);
        if tb == 0 {
            return dx_rev(DXE_INSUF_LIQ);
        }
    } else if tb == 65535 {
        return dx_rev(DXE_INSUF_LIQ);
    }
    let lv = dx_alloc(64);
    r = dx_lvl_read(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    let o = dx_order_new();
    r = dx_oread(o, load64(lv), key32);
    if r != NP_OK {
        return r;
    }
    let amt = dx_w();
    w_copy(amt, amount);
    w_zero(out);
    let it = 0;
    while w_is_zero(amt) == 0 fuel 100000 {
        let mark = dx_hp;
        let ok = 0;
        if exact_in {
            ok = dx_step_in(amt, o, is_bid);
        } else {
            ok = dx_step_out(amt, o, is_bid);
        }
        if ok == 0 {
            return dx_overflow();
        }
        if w_lt(dx_s_fill, o + 160) {
            r = dx_partial_fill(bk, o, lv, dx_s_fill, taker20);
            if r != NP_OK {
                return r;
            }
            w_add(out, out, dx_s_acc);
            if dx_fits128(out) == 0 {
                return dx_overflow();
            }
            return NP_OK;
        }
        let acc = dx_alloc(64);
        w_copy(acc, dx_s_acc);
        w_copy(acc + 32, dx_s_next);
        r = dx_fill_order(bk, o, lv, taker20);
        if r != NP_OK {
            return r;
        }
        w_add(out, out, acc);
        if dx_fits128(out) == 0 {
            return dx_overflow();
        }
        if dx_has == 0 {
            if w_is_zero(acc + 32) == 0 {
                return dx_rev(DXE_INSUF_LIQ);
            }
            return NP_OK;
        }
        w_copy(amt, acc + 32);
        dx_hp = mark;
        it = it + 1;
    }
    return NP_OK;
}

// ---- routes ------------------------------------------------------------------------
// Route: dx_rn hops of (book key 32, base_for_quote) at dx_route + 40 * i.

var dx_route: u64;
var dx_rn: u64;

// validate_and_build_route(path of n tokens at p, 32 bytes each).
fn dx_build_route(p: u64, n: u64) -> u64 {
    dx_rn = 0;
    let q = dx_alloc(32);
    let i = 0;
    while i + 1 < n fuel DX_RCAP {
        let mark = dx_hp;
        let tin = p + 32 * i;
        let tout = p + 32 * (i + 1);
        if np_is_tip20(tin) == 0 {
            return dx_rev(E_INVALID_TOKEN_T20);
        }
        let r = 0;
        if gas_tempo >= Fork.T3 {
            r = dx_not_paused(tin);
            if r != NP_OK {
                return r;
            }
        }
        r = dx_quote_of(tin, q);
        if r != NP_OK {
            return r;
        }
        let base = tin;
        let quote = tout;
        if hd_eq(q, tout, 20) == 0 {
            if np_is_tip20(tout) == 0 {
                return dx_rev(E_INVALID_TOKEN_T20);
            }
            r = dx_quote_of(tout, q);
            if r != NP_OK {
                return r;
            }
            if hd_eq(q, tin, 20) == 0 {
                return dx_rev(DXE_PAIR_NONE);
            }
            base = tout;
            quote = tin;
        }
        let e = dx_route + 40 * dx_rn;
        dx_book_key(e, base, quote);
        let bk = dx_book_new(e);
        r = dx_book_read(bk);
        if r != NP_OK {
            return r;
        }
        if dx_book_init(bk) == 0 {
            return dx_rev(DXE_PAIR_NONE);
        }
        store64(e + 32, hd_eq(tin, base, 20));
        dx_rn = dx_rn + 1;
        dx_hp = mark;
        i = i + 1;
    }
    return NP_OK;
}

// find_path_to_root(token) into path p (32 bytes each, DX_PCAP entries);
// count into dx_u. Gas bounds the depth: every hop is a new token's quote
// slot (a cold SLOAD, 2100 gas; quote links form no cycle) under a 30M
// per-tx cap, so a path stays below 14300 entries. A warm loop would run
// out of gas (100 per hop) before the fuel.
const DX_PCAP = 16384;
const DX_RCAP = 32768;
var dx_pbuf: u64;          // 4 * DX_PCAP entries of 32 bytes: path_in, path_out, trade path

fn dx_path_root(tok20: u64, p: u64) -> u64 {
    hd_zero(p, 32);
    hd_copy(p, tok20, 20);
    let n = 1;
    while hd_eq(p + 32 * (n - 1), dx_pusd, 20) == 0 fuel 400000 {
        if n == DX_PCAP {
            return np_uns(46);                  // unreachable: see above
        }
        let cur = p + 32 * (n - 1);
        if np_is_tip20(cur) == 0 {
            return dx_rev(E_INVALID_TOKEN_T20);
        }
        hd_zero(p + 32 * n, 32);
        let r = dx_quote_of(cur, p + 32 * n);
        if r != NP_OK {
            return r;
        }
        n = n + 1;
    }
    dx_u = n;
    return NP_OK;
}

// find_trade_path(token_in, token_out) -> dx_route / dx_rn.
fn dx_find_path(tin: u64, tout: u64) -> u64 {
    if hd_eq(tin, tout, 20) {
        return dx_rev(DXE_IDENTICAL);
    }
    if np_is_tip20(tin) == 0 || np_is_tip20(tout) == 0 {
        return dx_rev(DXE_INVALID_TOKEN);
    }
    let qi = dx_alloc(32);
    let qo = dx_alloc(32);
    let r = dx_quote_of(tin, qi);
    if r != NP_OK {
        return r;
    }
    r = dx_quote_of(tout, qo);
    if r != NP_OK {
        return r;
    }
    let pin = dx_pbuf;
    let pout = dx_pbuf + 32 * DX_PCAP;
    let path = dx_pbuf + 64 * DX_PCAP;
    if hd_eq(qi, tout, 20) || hd_eq(qo, tin, 20) {
        hd_zero(path, 64);
        hd_copy(path, tin, 20);
        hd_copy(path + 32, tout, 20);
        return dx_build_route(path, 2);
    }
    r = dx_path_root(tin, pin);
    if r != NP_OK {
        return r;
    }
    let nin = dx_u;
    r = dx_path_root(tout, pout);
    if r != NP_OK {
        return r;
    }
    let nout = dx_u;
    // LCA: the first token of path_in that is on path_out. Both paths end
    // at pathUSD and each token has one quote token, so the tokens they
    // share are their common suffix: its first token is the LCA (the same
    // token the reference's set lookup finds, in O(n + m)).
    let li = nin;
    let lo = nout;
    while li > 0 && lo > 0 fuel DX_PCAP {
        if hd_eq(pin + 32 * (li - 1), pout + 32 * (lo - 1), 20) == 0 {
            break;
        }
        li = li - 1;
        lo = lo - 1;
    }
    if li == nin {
        return dx_rev(DXE_PAIR_NONE);
    }
    // token_in .. LCA, then path_out before the LCA, reversed
    let n = 0;
    let i = 0;
    while i <= li fuel DX_PCAP {
        hd_copy(path + 32 * n, pin + 32 * i, 32);
        n = n + 1;
        i = i + 1;
    }
    let m = lo;
    while m > 0 fuel DX_PCAP {
        m = m - 1;
        hd_copy(path + 32 * n, pout + 32 * m, 32);
        n = n + 1;
    }
    return dx_build_route(path, n);
}

// ---- swaps -----------------------------------------------------------------------------

fn dx_swap_in(sender20: u64, tin: u64, tout: u64, amt_in: u64, min_out: u64) -> u64 {
    let r = dx_find_path(tin, tout);
    if r != NP_OK {
        return r;
    }
    r = dx_debit(sender20, tin, amt_in, 0);
    if r != NP_OK {
        return r;
    }
    let amt = dx_w();
    w_copy(amt, amt_in);
    let out = dx_w();
    dx_cd_n = 0;
    let i = 0;
    while i < dx_rn fuel DX_RCAP {
        let mark = dx_hp;                       // a hop's scratch is released
        let e = dx_route + 40 * i;
        r = dx_fill_walk(out, e, load64(e + 32), amt, sender20, 1);
        if r != NP_OK {
            return r;
        }
        w_copy(amt, out);
        dx_hp = mark;
        i = i + 1;
    }
    if w_lt(amt, min_out) {
        return dx_rev(DXE_INSUF_OUT);
    }
    r = dx_transfer(tout, sender20, amt);
    if r != NP_OK {
        return r;
    }
    r = dx_cd_flush();
    if r != NP_OK {
        return r;
    }
    let p = dx_alloc(32);
    w_to_be(p, 0, amt);
    return np_ret32(p);
}

fn dx_swap_out(sender20: u64, tin: u64, tout: u64, amt_out: u64, max_in: u64) -> u64 {
    let r = dx_find_path(tin, tout);
    if r != NP_OK {
        return r;
    }
    let amt = dx_w();
    w_copy(amt, amt_out);
    let res = dx_w();
    dx_cd_n = 0;
    let i = dx_rn;
    while i > 0 fuel DX_RCAP {
        i = i - 1;
        let mark = dx_hp;
        let e = dx_route + 40 * i;
        r = dx_fill_walk(res, e, load64(e + 32), amt, sender20, 0);
        if r != NP_OK {
            return r;
        }
        w_copy(amt, res);
        dx_hp = mark;
    }
    if w_gt(amt, max_in) {
        return dx_rev(DXE_MAX_IN);
    }
    r = dx_debit(sender20, tin, amt, 0);
    if r != NP_OK {
        return r;
    }
    r = dx_transfer(tout, sender20, amt_out);
    if r != NP_OK {
        return r;
    }
    r = dx_cd_flush();
    if r != NP_OK {
        return r;
    }
    let p = dx_alloc(32);
    w_to_be(p, 0, amt);
    return np_ret32(p);
}

// ---- quotes (T12+: per order, the swap's own walk without writes) ------------------

@span(bk, 160, o, 224) fn dx_next_after(bk: u64, o: u64, is_bid: u64) -> u64 {
    let next = load64(o + 200);
    if next != 0 {
        dx_has = 1;
        return dx_oread(o, next, bk + 96);
    }
    let r = dx_next_tick(bk, load64(o + 16), is_bid);
    if r != NP_OK {
        return r;
    }
    if dx_has == 0 {
        return NP_OK;
    }
    let lv = dx_alloc(64);
    r = dx_lvl_read(lv, bk, dx_nt, is_bid);
    if r != NP_OK {
        return r;
    }
    dx_has = 1;
    return dx_oread(o, load64(lv), bk + 96);
}

fn dx_quote_walk(out: u64, key32: u64, is_bid: u64, amount: u64, exact_in: u64) -> u64 {
    if gas_tempo < Fork.T12 {
        return dx_quote_tick(out, key32, is_bid, amount, exact_in);
    }
    let bk = dx_book_new(key32);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let tb = load64(bk + 72);
    if is_bid {
        tb = load64(bk + 64);
        if tb == 0 {
            return dx_rev(DXE_INSUF_LIQ);
        }
    } else if tb == 65535 {
        return dx_rev(DXE_INSUF_LIQ);
    }
    let lv = dx_alloc(64);
    r = dx_lvl_read(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    let o = dx_order_new();
    r = dx_oread(o, load64(lv), key32);
    if r != NP_OK {
        return r;
    }
    let amt = dx_w();
    w_copy(amt, amount);
    w_zero(out);
    while w_is_zero(amt) == 0 fuel 100000 {
        let mark = dx_hp;
        let ok = 0;
        if exact_in {
            ok = dx_step_in(amt, o, is_bid);
        } else {
            ok = dx_step_out(amt, o, is_bid);
        }
        if ok == 0 {
            return dx_overflow();
        }
        if w_lt(dx_s_fill, o + 160) {
            w_add(out, out, dx_s_acc);
            if dx_fits128(out) == 0 {
                return dx_overflow();
            }
            return NP_OK;
        }
        // a full fill settles (next_order_after's reads) before the total's
        // overflow check, as walk_resting_orders does
        let nx = dx_alloc(32);
        w_copy(nx, dx_s_next);
        let acc = dx_alloc(32);
        w_copy(acc, dx_s_acc);
        r = dx_next_after(bk, o, is_bid);
        if r != NP_OK {
            return r;
        }
        w_add(out, out, acc);
        if dx_fits128(out) == 0 {
            return dx_overflow();
        }
        if dx_has == 0 {
            if w_is_zero(nx) == 0 {
                return dx_rev(DXE_INSUF_LIQ);
            }
            return NP_OK;
        }
        w_copy(amt, nx);
        dx_hp = mark;
    }
    return NP_OK;
}

fn dx_quote(tin: u64, tout: u64, amt: u64, exact_in: u64) -> u64 {
    let r = dx_find_path(tin, tout);
    if r != NP_OK {
        return r;
    }
    let cur = dx_w();
    w_copy(cur, amt);
    let res = dx_w();
    let i = 0;
    while i < dx_rn fuel DX_RCAP {
        let k = i;
        if exact_in == 0 {
            k = dx_rn - 1 - i;
        }
        let e = dx_route + 40 * k;
        let mark = dx_hp;
        r = dx_quote_walk(res, e, load64(e + 32), cur, exact_in);
        if r != NP_OK {
            return r;
        }
        w_copy(cur, res);
        dx_hp = mark;
        i = i + 1;
    }
    let p = dx_alloc(32);
    w_to_be(p, 0, cur);
    return np_ret32(p);
}

// ---- cancel / withdraw ---------------------------------------------------------------

// cancel_active_order(order).
@span(o, 224) fn dx_cancel_active(o: u64) -> u64 {
    let bk = dx_book_new(o + 96);
    let tb = load64(o + 16);
    let is_bid = load64(o + 8);
    let lv = dx_alloc(64);
    let r = dx_lvl_read(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    let prev = load64(o + 192);
    let next = load64(o + 200);
    if prev != 0 {
        r = dx_unlink(prev, 2, next);
        if r != NP_OK {
            return r;
        }
    } else {
        store64(lv, next);
    }
    if next != 0 {
        r = dx_unlink(next, 1, prev);
        if r != NP_OK {
            return r;
        }
    } else {
        store64(lv + 8, prev);
    }
    let changed = 1;
    if gas_tempo >= Fork.T12 {
        changed = prev == 0 || next == 0;
    } else {
        if w_lt(lv + 32, o + 160) {
            return dx_overflow();
        }
        w_sub(lv + 32, lv + 32, o + 160);
    }
    if load64(lv) == 0 {
        r = dx_bit_write(bk, tb, is_bid, 0);
        if r != NP_OK {
            return r;
        }
        r = dx_book_read(bk);
        if r != NP_OK {
            return r;
        }
        let best = load64(bk + 72);
        if is_bid {
            best = load64(bk + 64);
        }
        if best == tb {
            r = dx_next_tick(bk, tb, is_bid);
            if r != NP_OK {
                return r;
            }
            let nb = dx_nt;
            if dx_has == 0 {
                if is_bid {
                    nb = 0;
                } else {
                    nb = 65535;
                }
            }
            r = dx_best_write(bk, is_bid, nb);
            if r != NP_OK {
                return r;
            }
        }
    }
    if changed {
        r = dx_lvl_write(lv, bk, tb, is_bid);
        if r != NP_OK {
            return r;
        }
    }
    r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    if is_bid {
        let q = dx_w();
        if dx_b2q(q, o + 160, tb, 1) == 0 {
            return dx_overflow();
        }
        r = dx_bal_inc(o + 64, bk + 32, q);
    } else {
        r = dx_bal_inc(o + 64, bk, o + 160);
    }
    if r != NP_OK {
        return r;
    }
    r = dx_delete_tracked(load64(o));
    if r != NP_OK {
        return r;
    }
    r = dx_credit_slots(o + 64, dx_u);
    if r != NP_OK {
        return r;
    }
    return dx_ev_cancelled(load64(o));
}

// unlink_neighbor_and_credit_maker(id, |s| orders[id].<field>().write(x)).
fn dx_unlink(id: u64, f: u64, x: u64) -> u64 {
    let before = 0;
    let r = 0;
    if gas_tempo >= Fork.T7 {
        r = tlg_storage_credits_read_credits(dx_a);
        if r != NP_OK {
            return r;
        }
        before = tlg_storage_credits_rd_credits;
    }
    r = dx_ofield_write64(id, f, x);
    if r != NP_OK {
        return r;
    }
    if gas_tempo < Fork.T7 {
        return NP_OK;
    }
    r = tlg_storage_credits_read_credits(dx_a);
    if r != NP_OK {
        return r;
    }
    if tlg_storage_credits_rd_credits < before {
        return np_uns(44);   // Fatal; unreachable: clearing slots only mints credits
    }
    let minted = tlg_storage_credits_rd_credits - before;
    if minted == 0 {
        return NP_OK;
    }
    let mk = dx_alloc(32);
    r = dx_omaker(id, mk);
    if r != NP_OK {
        return r;
    }
    return dx_credit_slots(mk, minted);
}

fn dx_cancel(sender20: u64, id: u64) -> u64 {
    let o = dx_order_new();
    let r = dx_oread(o, id, 0);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(o + 64, 20) {
        return dx_rev(DXE_ORDER_NONE);
    }
    if hd_eq(o + 64, sender20, 20) == 0 {
        return dx_rev(DXE_UNAUTHORIZED);
    }
    if w_is_zero(o + 160) {
        return dx_rev(DXE_ORDER_NONE);
    }
    r = dx_cancel_active(o);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

fn dx_withdraw(user20: u64, tok20: u64, amt: u64) -> u64 {
    let cur = dx_w();
    let r = dx_bal_read(cur, user20, tok20);
    if r != NP_OK {
        return r;
    }
    if w_lt(cur, amt) {
        return dx_rev(DXE_INSUF_BAL);
    }
    r = dx_bal_sub(user20, tok20, amt);
    if r != NP_OK {
        return r;
    }
    r = dx_transfer(tok20, user20, amt);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// ---- dispatch ---------------------------------------------------------------------

// uint128 argument i into w; 0 when the word is not a valid uint128.
@total fn dx_arg_u128(w: u64, inp: u64, i: u64) -> u64 {
    let p = np_arg(inp, i);
    if gas_tempo < Fork.T11 {
        w_from_be(w, p, 16, 16);               // lax decoding: the low 16 bytes
        return 1;
    }
    if hd_iszero(p, 16) == 0 {
        return 0;
    }
    w_from_be(w, p, 0, 32);
    return 1;
}

// int16 argument i as a biased tick into dx_u; 0 when not sign-extended.
@total fn dx_arg_i16(inp: u64, i: u64) -> u64 {
    let p = np_arg(inp, i);
    let hi = load8(p + 30);
    if gas_tempo < Fork.T11 {
        dx_u = ((hi << 8) | load8(p + 31)) ^ 0x8000;   // lax: the low 2 bytes
        return 1;
    }
    let fill = 0;
    if hi >= 128 {
        fill = 255;
    }
    let k = 0;
    while k < 30 fuel 30 {
        if load8(p + k) != fill {
            return 0;
        }
        k = k + 1;
    }
    dx_u = ((hi << 8) | load8(p + 31)) ^ 0x8000;
    return 1;
}

@total fn dx_arg_bool(inp: u64, i: u64) -> u64 {
    let p = np_arg(inp, i);
    if gas_tempo < Fork.T11 {
        dx_has = hd_iszero(p, 32) == 0;          // lax: any nonzero word is true
        return 1;
    }
    if hd_iszero(p, 31) == 0 || load8(p + 31) > 1 {
        dx_has = 2;
        return 0;
    }
    dx_has = load8(p + 31);
    return 1;
}

fn dx_ret_u128(w: u64) -> u64 {
    let p = dx_alloc(32);
    w_to_be(p, 0, w);
    return np_ret32(p);
}

@total fn dx_unknown(sel: u64) -> u64 {
    np_rev(0xaa4bc69a);
    let npo1 = np_o();
    hd_zero(npo1 + 4, 32);
    store8(npo1 + 4, (sel >> 24) & 255);
    store8(npo1 + 5, (sel >> 16) & 255);
    store8(npo1 + 6, (sel >> 8) & 255);
    store8(npo1 + 7, sel & 255);
    np_out_len = 36;
    return NP_REV;
}

fn np_dex(caller20: u64, inp: u64, n: u64) -> u64 {
    dx_init();
    dx_hp = 0;
    dx_cd_n = 0;
    dx_panic = 0;
    let r = np_use(np_input_cost(n));
    if r != NP_OK {
        return r;
    }
    if n < 4 {
        if gas_tempo >= Fork.T1 {
            return np_rev_empty();
        }
        return NP_OOG;
    }
    let sel = np_be(inp, 4);
    if np_abi_ok(PA_DEX, inp, n) == 0 {
        return np_rev_empty();
    }
    let a0 = dx_w();
    let a1 = dx_w();
    if sel == 0xf8856c0f || sel == 0xf0122b75 {
        // swapExactAmountIn / swapExactAmountOut(tokenIn, tokenOut, amount, limit)
        dx_ncalls[0] = wadd(dx_ncalls[0], 1);
        if np_need(n, 4) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || dx_arg_u128(a0, inp, 2) == 0 || dx_arg_u128(a1, inp, 3) == 0 {
            return np_rev_empty();
        }
        r = dx_preserve();
        if r != NP_OK {
            return r;
        }
        if sel == 0xf8856c0f {
            return dx_swap_in(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), a0, a1);
        }
        return dx_swap_out(caller20, np_arg_addr(inp, 0), np_arg_addr(inp, 1), a0, a1);
    }
    if sel == 0xe7c98f1a || sel == 0x1576fa0e {
        // quoteSwapExactAmountIn / Out(tokenIn, tokenOut, amount)
        dx_ncalls[1] = wadd(dx_ncalls[1], 1);
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 || dx_arg_u128(a0, inp, 2) == 0 {
            return np_rev_empty();
        }
        return dx_quote(np_arg_addr(inp, 0), np_arg_addr(inp, 1), a0, sel == 0xe7c98f1a);
    }
    if sel == 0x63813125 || sel == 0x922828f1 {
        // place(token, amount, isBid, tick) / placeFlip(..., flipTick)
        dx_ncalls[2] = wadd(dx_ncalls[2], 1);
        let fl = sel == 0x922828f1;
        if np_need(n, 4 + fl) == 0 || np_arg_addr_ok(inp, 0) == 0 || dx_arg_u128(a0, inp, 1) == 0 || dx_arg_bool(inp, 2) == 0 {
            return np_rev_empty();
        }
        let is_bid = dx_has;
        if dx_arg_i16(inp, 3) == 0 {
            return np_rev_empty();
        }
        let tb = dx_u;
        let ftb = 32768;
        if fl {
            if dx_arg_i16(inp, 4) == 0 {
                return np_rev_empty();
            }
            ftb = dx_u;
        }
        r = dx_preserve();
        if r != NP_OK {
            return r;
        }
        r = dx_place(caller20, np_arg_addr(inp, 0), a0, is_bid, tb, fl, ftb, 0);
        if r != NP_OK {
            return r;
        }
        w_set64(a1, dx_u);
        return dx_ret_u128(a1);
    }
    if sel == 0x81649d06 {
        // cancel(orderId)
        dx_ncalls[3] = wadd(dx_ncalls[3], 1);
        if np_need(n, 1) == 0 || dx_arg_u128(a0, inp, 0) == 0 {
            return np_rev_empty();
        }
        r = dx_preserve();
        if r != NP_OK {
            return r;
        }
        if w_fits64(a0) == 0 {
            return dx_big_id_op(sel, caller20, a0);
        }
        return dx_cancel(caller20, w_low64(a0));
    }
    if sel == 0x08fab167 {
        // withdraw(token, amount)
        dx_ncalls[4] = wadd(dx_ncalls[4], 1);
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || dx_arg_u128(a0, inp, 1) == 0 {
            return np_rev_empty();
        }
        r = dx_preserve();
        if r != NP_OK {
            return r;
        }
        return dx_withdraw(caller20, np_arg_addr(inp, 0), a0);
    }
    if sel == 0x9ccb0744 {
        // createPair(base)
        dx_ncalls[5] = wadd(dx_ncalls[5], 1);
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        r = dx_preserve();
        if r != NP_OK {
            return r;
        }
        r = dx_create_pair(np_arg_addr(inp, 0));
        if r != NP_OK {
            return r;
        }
        return np_ret32(dx_key);
    }
    if sel == 0xf7888aec {
        // balanceOf(user, token)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        r = dx_bal_read(a0, np_arg_addr(inp, 0), np_arg_addr(inp, 1));
        if r != NP_OK {
            return r;
        }
        return dx_ret_u128(a0);
    }
    if sel == 0x2a58b330 {
        // nextOrderId()
        r = dx_next_id();
        if r != NP_OK {
            return r;
        }
        return np_ret64(dx_u);
    }
    if sel == 0xcd27ca82 {
        // pairKey(tokenA, tokenB)
        if np_need(n, 2) == 0 || np_arg_addr_ok(inp, 0) == 0 || np_arg_addr_ok(inp, 1) == 0 {
            return np_rev_empty();
        }
        let k = dx_alloc(32);
        dx_book_key(k, np_arg_addr(inp, 0), np_arg_addr(inp, 1));
        return np_ret32(k);
    }
    r = dx_more(caller20, inp, n, sel);
    if r != NP_NOTPC {
        return r;
    }
    return dx_unknown(sel);
}


// ---- views and the remaining entry points ---------------------------------------------

// int16 return word.
@total fn dx_ret_tick(tb: u64) -> u64 {
    dx_word_tick(np_o(), tb);
    np_out_len = 32;
    return NP_OK;
}

// getTickLevel(base, tick, isBid) -> (head, tail, totalLiquidity).
fn dx_view_level(base20: u64, tb: u64, is_bid: u64) -> u64 {
    if np_is_tip20(base20) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let q = dx_alloc(32);
    let r = dx_quote_of(base20, q);
    if r != NP_OK {
        return r;
    }
    let key = dx_alloc(32);
    dx_book_key(key, base20, q);
    let bk = dx_book_new(key);
    let lv = dx_alloc(64);
    r = dx_lvl_read(lv, bk, tb, is_bid);
    if r != NP_OK {
        return r;
    }
    if gas_tempo >= Fork.T12 {
        w_zero(lv + 32);
        let id = load64(lv);
        let o = dx_order_new();
        while id != 0 fuel 1000000 {
            let mark = dx_hp;
            r = dx_oread(o, id, key);
            if r != NP_OK {
                return r;
            }
            w_add(lv + 32, lv + 32, o + 160);
            if dx_fits128(lv + 32) == 0 {
                return dx_overflow();
            }
            id = load64(o + 200);
            dx_hp = mark;
        }
    }
    let npo1 = np_o();
    hd_zero(npo1, 96);
    hd_put64be(npo1 + 24, load64(lv));
    hd_put64be(npo1 + 56, load64(lv + 8));
    w_to_be(npo1, 64, lv + 32);
    np_out_len = 96;
    return NP_OK;
}

// books(pairKey) -> (base, quote, bestBidTick, bestAskTick).
fn dx_view_book(key32: u64) -> u64 {
    let bk = dx_book_new(key32);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let npo1 = np_o();
    hd_zero(npo1, 64);
    hd_copy(npo1 + 12, bk, 20);
    hd_copy(npo1 + 44, bk + 32, 20);
    dx_word_tick(npo1 + 64, load64(bk + 64));
    dx_word_tick(npo1 + 96, load64(bk + 72));
    np_out_len = 128;
    return NP_OK;
}

// getOrder(orderId) -> Order (11 static words).
fn dx_view_order(id: u64) -> u64 {
    let o = dx_order_new();
    let r = dx_oread(o, id, 0);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(o + 64, 20) {
        return dx_rev(DXE_ORDER_NONE);
    }
    r = dx_next_id();
    if r != NP_OK {
        return r;
    }
    if load64(o) >= dx_u {
        return dx_rev(DXE_ORDER_NONE);
    }
    let p = np_o();
    hd_zero(p, 352);
    hd_put64be(p + 24, load64(o));
    hd_copy(p + 44, o + 64, 20);
    hd_copy(p + 64, o + 96, 32);
    store8(p + 127, load64(o + 8) != 0);
    dx_word_tick(p + 128, load64(o + 16));
    w_to_be(p, 160, o + 128);
    w_to_be(p, 192, o + 160);
    hd_put64be(p + 248, load64(o + 192));
    hd_put64be(p + 280, load64(o + 200));
    store8(p + 319, load64(o + 24) != 0);
    dx_word_tick(p + 320, load64(o + 32));
    np_out_len = 352;
    return NP_OK;
}

// book_key_index(key): PairDoesNotExist for an uninitialized book; the
// 1-based book id into dx_u (0: unset).
fn dx_key_index(key32: u64) -> u64 {
    let bk = dx_book_new(key32);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    if dx_book_init(bk) == 0 {
        return dx_rev(DXE_PAIR_NONE);
    }
    dx_u = load64(bk + 80);
    return NP_OK;
}

fn dx_set_book_index(index: u64) -> u64 {
    let key = dx_alloc(32);
    let r = dx_key_for_index(index, key);
    if r != NP_OK {
        return r;
    }
    r = dx_key_index(key);
    if r != NP_OK {
        return r;
    }
    if dx_u != 0 {
        if dx_u - 1 == index {
            np_out_len = 0;
            return NP_OK;
        }
        return dx_rev(DXE_INDEX_SET);
    }
    let bk = dx_book_new(key);
    r = dx_fwrite64(dx_bslot(bk, 4), 4, 4, index + 1);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// is_authorized_for_token(token, user, role) -> tlg_tip403_registry_rd_auth_out: a policy lookup
// error (is_policy_lookup_error: T2+ PolicyNotFound or InvalidPolicyType,
// before T2 Panic(0x11)) reads as false; other reverts propagate.
fn dx_auth_token(tok20: u64, user20: u64, role: u64) -> u64 {
    if np_is_tip20(tok20) == 0 {
        return dx_rev(E_INVALID_TOKEN_T20);
    }
    let r = tlg_tip403_registry_do_token_policy_id(tok20);
    if r != NP_OK {
        return r;
    }
    r = tlg_tip403_registry_do_is_authorized_as(tlg_tip403_registry_rd_view_out, user20, np_auth_role(role));
    if r == NP_REV && np_out_len >= 4 {
        let sel = np_be(np_o(), 4);
        let lookup = 0;
        if gas_tempo >= Fork.T2 {
            lookup = sel == 0x720caa4f || sel == 0xcb9f942f;
        } else if sel == 0x4e487b71 && np_out_len >= 36 {
            let npo1 = np_o();
            lookup = hd_iszero(npo1 + 4, 31) && load8(npo1 + 35) == 0x11;
        }
        if lookup {
            tlg_tip403_registry_rd_auth_out = 0;
            np_out_len = 0;
            return NP_OK;
        }
    }
    return r;
}

fn dx_cancel_stale(id: u64) -> u64 {
    let o = dx_order_new();
    let r = dx_oread(o, id, 0);
    if r != NP_OK {
        return r;
    }
    if hd_iszero(o + 64, 20) {
        return dx_rev(DXE_ORDER_NONE);
    }
    let bk = dx_book_new(o + 96);
    r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let tin = bk;
    let tout = bk + 32;
    if load64(o + 8) {
        tin = bk + 32;
        tout = bk;
    }
    r = dx_auth_token(tin, o + 64, NP_ROLE_SENDER);
    if r != NP_OK {
        return r;
    }
    let ok = tlg_tip403_registry_rd_auth_out;
    if ok && gas_tempo >= Fork.T4 {
        r = dx_auth_token(tout, o + 64, NP_ROLE_RECIPIENT);
        if r != NP_OK {
            return r;
        }
        ok = tlg_tip403_registry_rd_auth_out;
    }
    if ok {
        return dx_rev(DXE_NOT_STALE);
    }
    r = dx_cancel_active(o);
    if r != NP_OK {
        return r;
    }
    np_out_len = 0;
    return NP_OK;
}

// uint32 argument into dx_u; 0 when invalid.
@total fn dx_arg_u32(inp: u64, i: u64) -> u64 {
    let p = np_arg(inp, i);
    if gas_tempo < Fork.T11 {
        dx_u = np_be(p + 28, 4);                 // lax: the low 4 bytes
        return 1;
    }
    if hd_iszero(p, 28) == 0 {
        return 0;
    }
    dx_u = np_be(p + 28, 4);
    return 1;
}

// Views and entry points not in np_dex's main list; NP_NOTPC when sel is none.
fn dx_more(caller20: u64, inp: u64, n: u64, sel: u64) -> u64 {
    let a0 = dx_w();
    if sel == 0xa1634b14 {
        return dx_ret_tick(DX_MIN_TB);
    }
    if sel == 0x6882a888 {
        return dx_ret_tick(DX_MAX_TB);
    }
    if sel == 0x46ca626b {
        return dx_ret_tick(32778);
    }
    if sel == 0xc33f59d3 {
        return np_ret64(100000);
    }
    if sel == 0x40bf2aa4 {
        return np_ret64(100000000);
    }
    if sel == 0xad9f20a6 {
        return np_ret64(98000);
    }
    if sel == 0x01c11d96 {
        return np_ret64(102000);
    }
    if sel == 0x269a311d {
        // tickToPrice(int16)
        if np_need(n, 1) == 0 || dx_arg_i16(inp, 0) == 0 {
            return np_rev_empty();
        }
        let tb = dx_u & 0xffff;              // dx_arg_i16: a biased 16-bit tick
        if gas_tempo >= Fork.T2 {
            // tick % 10 != 0 (sign-independent)
            let t = tb;
            if t < 32768 {
                t = 32768 - t;
            } else {
                t = t - 32768;
            }
            if t % 10 != 0 {
                return dx_rev(DXE_INVALID_TICK);
            }
        }
        if tb < 32768 && 32768 - tb > 100000 {
            return np_ret64(0);
        }
        return np_ret64(67232 + tb);
    }
    if sel == 0x87b4e352 {
        // priceToTick(uint32)
        if np_need(n, 1) == 0 || dx_arg_u32(inp, 0) == 0 {
            return np_rev_empty();
        }
        let price = dx_u & 0xffffffff;       // dx_arg_u32: 4 bytes
        if price < 98000 || price > 102000 {
            // (price as i32 - 100000) as i16
            let tv = (price + 0x100000000 - 100000) & 0xffff;
            return dx_rev_tick(DXE_TICK_OOB, tv ^ 0x8000);
        }
        let tb2 = price - 67232;
        if gas_tempo >= Fork.T2 && (tb2 - DX_MIN_TB) % 10 != 0 {
            return dx_rev(DXE_INVALID_TICK);
        }
        return dx_ret_tick(tb2);
    }
    if sel == 0x949bc662 {
        // getTickLevel(base, tick, isBid)
        if np_need(n, 3) == 0 || np_arg_addr_ok(inp, 0) == 0 || dx_arg_i16(inp, 1) == 0 {
            return np_rev_empty();
        }
        let tb3 = dx_u;
        if dx_arg_bool(inp, 2) == 0 {
            return np_rev_empty();
        }
        return dx_view_level(np_arg_addr(inp, 0), tb3, dx_has);
    }
    if sel == 0x0c0dee70 {
        // books(pairKey)
        if np_need(n, 1) == 0 {
            return np_rev_empty();
        }
        return dx_view_book(np_arg(inp, 0));
    }
    if sel == 0x117d4128 || sel == 0x928b0e7f {
        // getOrder(orderId) / cancelStaleOrder(orderId)
        if np_need(n, 1) == 0 || dx_arg_u128(a0, inp, 0) == 0 {
            return np_rev_empty();
        }
        let r = 0;
        if sel == 0x928b0e7f {
            r = dx_preserve();
            if r != NP_OK {
                return r;
            }
        }
        if w_fits64(a0) == 0 {
            return dx_big_id_op(sel, caller20, a0);
        }
        if sel == 0x117d4128 {
            return dx_view_order(w_low64(a0));
        }
        return dx_cancel_stale(w_low64(a0));
    }
    if sel == 0x4d65338b {
        // storageCredits(user), T7+
        if gas_tempo < Fork.T7 {
            return dx_unknown(sel);
        }
        if np_need(n, 1) == 0 || np_arg_addr_ok(inp, 0) == 0 {
            return np_rev_empty();
        }
        let v = dx_alloc(32);
        let r2 = dx_sload(dx_cslot(np_arg_addr(inp, 0)), v);
        if r2 != NP_OK {
            return r2;
        }
        return np_ret32(v);
    }
    if sel == 0x61285475 || sel == 0x3c047a7a || sel == 0xaecbd005 {
        // bookIndexForKey(bytes32) / bookKeyForIndex(uint32) / setBookIndex(uint32), T8+
        if gas_tempo < Fork.T8 {
            return dx_unknown(sel);
        }
        if sel == 0x61285475 {
            if np_need(n, 1) == 0 {
                return np_rev_empty();
            }
            let r3 = dx_key_index(np_arg(inp, 0));
            if r3 != NP_OK {
                return r3;
            }
            hd_zero(np_o(), 64);
            if dx_u != 0 {
                let npo1 = np_o();
                store8(npo1 + 31, 1);
                hd_put64be(npo1 + 56, dx_u - 1);
            }
            np_out_len = 64;
            return NP_OK;
        }
        if np_need(n, 1) == 0 || dx_arg_u32(inp, 0) == 0 {
            return np_rev_empty();
        }
        let index = dx_u;
        if sel == 0x3c047a7a {
            let k = dx_alloc(32);
            let r4 = dx_key_for_index(index, k);
            if r4 != NP_OK {
                return r4;
            }
            return np_ret32(k);
        }
        let r5 = dx_preserve();
        if r5 != NP_OK {
            return r5;
        }
        return dx_set_book_index(index);
    }
    return NP_NOTPC;
}


// Pre-T12 per-tick quotes (quote_exact_in_per_tick / quote_exact_out_per_tick):
// aggregate liquidity per tick, one rounding per tick.
fn dx_quote_tick(out: u64, key32: u64, is_bid: u64, amount: u64, exact_in: u64) -> u64 {
    let bk = dx_book_new(key32);
    let r = dx_book_read(bk);
    if r != NP_OK {
        return r;
    }
    let tb = load64(bk + 72);
    if is_bid {
        tb = load64(bk + 64);
    }
    if tb == 0 || tb == 65535 {
        return dx_rev(DXE_INSUF_LIQ);
    }
    let rem = dx_w();
    w_copy(rem, amount);
    w_zero(out);
    let lv = dx_alloc(64);
    let fill = dx_w();
    let a = dx_w();
    let b = dx_w();
    while w_is_zero(rem) == 0 fuel 100000 {
        let mark = dx_hp;
        r = dx_lvl_read(lv, bk, tb, is_bid);
        if r != NP_OK {
            return r;
        }
        let tot = lv + 32;
        if w_is_zero(tot) {
            r = dx_next_tick(bk, tb, is_bid);
            if r != NP_OK {
                return r;
            }
            if dx_has == 0 {
                return dx_rev(DXE_INSUF_LIQ);
            }
            tb = dx_nt;
        } else {
            if exact_in {
                // a = amount_out_tick, b = amount_consumed
                if is_bid {
                    dx_wmin(fill, rem, tot);
                    if dx_b2q(a, fill, tb, 0) == 0 {
                        return dx_overflow();
                    }
                    w_copy(b, fill);
                } else {
                    let bg = dx_w();
                    if dx_q2b(bg, rem, tb, 0) == 0 {
                        return dx_overflow();
                    }
                    dx_wmin(fill, bg, tot);
                    if dx_b2q(b, fill, tb, 1) == 0 {
                        return dx_overflow();
                    }
                    w_copy(a, fill);
                }
                if w_lt(rem, b) {
                    return dx_overflow();
                }
                w_sub(rem, rem, b);
                w_add(out, out, a);
            } else {
                // a = amount_in_tick, b = amount_out_tick
                if is_bid {
                    let bn = dx_w();
                    if dx_q2b(bn, rem, tb, 1) == 0 {
                        return dx_overflow();
                    }
                    dx_wmin(fill, bn, tot);
                    w_copy(a, fill);
                    if dx_b2q(b, fill, tb, 0) == 0 {
                        return dx_overflow();
                    }
                    dx_wmin(b, b, rem);
                } else {
                    dx_wmin(fill, rem, tot);
                    if dx_b2q(a, fill, tb, 1) == 0 {
                        return dx_overflow();
                    }
                    w_copy(b, fill);
                }
                if w_lt(rem, b) {
                    w_zero(rem);
                } else {
                    w_sub(rem, rem, b);
                }
                w_add(out, out, a);
            }
            if dx_fits128(out) == 0 {
                return dx_overflow();
            }
            if w_eq(fill, tot) == 0 {
                return NP_OK;
            }
            r = dx_next_tick(bk, tb, is_bid);
            if r != NP_OK {
                return r;
            }
            if dx_has == 0 && w_is_zero(rem) == 0 {
                return dx_rev(DXE_INSUF_LIQ);
            }
            tb = dx_nt;
        }
        dx_hp = mark;
    }
    return NP_OK;
}

@legacy;
