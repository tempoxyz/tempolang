// Stablecoin DEX, node-bound (gen0): the selectors of Tempo's StablecoinDEX
// (crates/precompiles/src/stablecoin_dex/{mod,dispatch}.rs) that the node
// runs from this program, over the reference's real storage layout, one
// slice at a time; node/pc_dex.tl keeps the rest (node abi_group PA_DEX
// else np_dex_rest). examples/precompiles/stablecoin_dex.tl is the one-book
// model of the state-changing surface the oracle checks; this program binds
// storage, so its cells are the reference's fields:
//   slot 2 balances: Mapping<Address, Mapping<Address, u128>>
//   slot 3 next_order_id: u128
//   slot 5 dex_storage_credits: Mapping<Address, u64>
// Slice 1: the constant views (MIN_TICK .. MAX_PRICE), nextOrderId and
// balanceOf. A u128 field reads as u128::from_word (Panic(0x11) above it);
// a view returns its value as a full ABI word.
// Slice 2: withdraw(token, amount) (mod.rs withdraw, dispatch's mutate):
// preserve_storage_credits first (the host input kept), the balance read, its
// check, sub_balance's own read and write, then the TIP-20 transfer from
// the DEX to the user (node emit, after the write).
// Slice 3: books(pairKey) (mod.rs books: a plain read of the Orderbook at
// slot 0, no existence check): base (word 0), quote (word 1) and the best
// bid and ask ticks (word 4: int16 at bytes 30..31 and 28..29, below the
// book id), the ticks sign-extended to their ABI words.
// Slice 4: tickToPrice(int16) (mod.rs, orderbook.rs): price = 100000 +
// tick; from T2 a tick not a multiple of TICK_SPACING is InvalidTick. A tick
// arrives as its 16 low bits (two's complement), as alloy's int16 before T11
// (np_abi_ok checks the rest). Word 4 is read whole
// and split here, so the program stays unpacked (withdraw's bool host input
// needs that: gen0 orders it against no pending packed writes).
// Slice 5: priceToTick(uint32) (mod.rs price_to_tick): outside MIN_PRICE ..
// MAX_PRICE, TickOutOfBounds with the computed (price as i32 - 100000) as
// i16, a let the revert declares (node revert ERR = SEL (let NAME)); from T2
// a price not a multiple of TICK_SPACING is InvalidTick; else the tick
// price - 100000 as an int16 word. A price arrives as its 4 low bytes, as
// alloy's uint32 before T11.
// Slice 6: storageCredits(user) (T7+, mod.rs storage_credits): the user's
// TIP-1060 DEX credits, a u64 read with from_word (Panic(0x11) above it).
// Slice 7 (T8+): bookIndexForKey(key) (mod.rs book_key_index: the book read
// whole, its words 0, 1 and 4, PairDoesNotExist when its base is zero,
// then book_id's 1-based index, bytes 4..7 from the low end of word 4, as
// (bool, uint32)) and bookKeyForIndex(index) (book_key_for_index, Vec::at
// of book_keys at slot 4: its length, Panic(0x11) past u32, then
// PairDoesNotExist at or past it, else element index).
// Slice 9: createPair(base) (mod.rs create_pair, a mutate) and place's
// auto-create (node entry create_pair): the abi's witness key, which
// np_dex_cp_key computes after preserve_storage_credits (as the abi's
// other mutates, first) by the reference's checks before the book
// (TIP20Factory::is_tip20 of base, its quote_token, both currencies USD and
// the quote a TIP-20; dx_cp_pre, which place's auto-create runs too),
// compute_book_key, and the quote into pair_quote. The op reads the book
// whole (PairAlreadyExists when initialized), from T8 the book index
// (book_keys' length, its 0-based index + 1), writes the Orderbook's words
// 0, 1 and 4 (before T4 each loaded first, the field writes' group load,
// and word 4's bytes above the id kept; from T4 word 4 from zero), pushes the key (the length read again, the
// length + 1); np_dex_cp_push, a node emit after the op (place's
// auto-create calls it after the entry), stores the element and emits
// PairCreated(key, base, quote): stores of two slots and a log commute
// (gas, state and logs alike).
// Slice 8 (T8+): setBookIndex(index) (mod.rs set_book_index, a mutate:
// preserve_storage_credits first, the host input kept): book_key_for_index
// (as bookKeyForIndex), then book_key_index (the book read whole, as
// bookIndexForKey); a set index equal to it returns, any other is
// IndexAlreadySet; else book_id := index + 1, a packed field write (word 4
// loaded again, then stored with its other bytes).
ledger stablecoin_dex_node;

// int16 ticks as ABI words: two's complement, sign-extended
const MIN_TICK_WORD: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129637936;
const MAX_TICK: u256 = 2000;
const NO_TOKEN: address = 0;
const TICK_SPACING: u256 = 10;
const PRICE_SCALE: u256 = 100000;
const MIN_ORDER_AMOUNT: u256 = 100000000;
const MIN_PRICE: u256 = 98000;
const MAX_PRICE: u256 = 102000;
// 2^256 - 65536: an int16 below zero, stored as its 16-bit two's complement
// t, is the ABI word t + NEG16
// 2^256 - 100000: a price below PRICE_SCALE, less it, as an int16 ABI word
const NEG_SCALE: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129539936;
const NEG16: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129574400;

state book_base: map[bytes32] address;
state book_quote: map[bytes32] address;
// word 4 of the Orderbook: ticks and book id
state book_ticks: map[bytes32] u256;
state balances: map[address][address] u256;
state next_order_id: u256;
// book_keys (slot 4): its length and elements
state book_keys_len: u256;
state book_keys: map[u64] bytes32;
state dex_storage_credits: map[address] u256;
// the call's return word (a ghost, not storage)
state out: u256;
// books' return words
state out_base: address;
state out_quote: address;
state out_bid: u256;
state out_key: bytes32;
// preserve_storage_credits ran: a host input, read first, whose host step
// sets the DEX's storage-credit mode and fails as it does (never false)
extern kept: bool;
// before T2: no TICK_SPACING check on the tick views
extern pre_t2: bool;
// setBookIndex's witness: the key at its index, peeked by the host
extern book_key_at: bytes32;
// createPair's witness and the base's quote token, set by the host
extern pair_key_at: bytes32;
extern pair_quote: address;
extern pre_t4: bool;
extern pre_t8: bool;

op min_tick() {
    out = MIN_TICK_WORD;
}

op max_tick() {
    out = MAX_TICK;
}

op tick_spacing() {
    out = TICK_SPACING;
}

op price_scale() {
    out = PRICE_SCALE;
}

op min_order_amount() {
    out = MIN_ORDER_AMOUNT;
}

op min_price() {
    out = MIN_PRICE;
}

op max_price() {
    out = MAX_PRICE;
}

// next_order_id(): the stored id, at least 1 (mod.rs: read()?.max(1))
op get_next_order_id() {
    let id = next_order_id;
    if id == 0 {
        out = 1;
    } else {
        out = id;
    }
}

op balance_of(user: address, token: address) {
    out = balances[user][token];
}

// the book's words are read (into ghosts) before its check, as the
// reference's struct read
op book_index_for_key(key: bytes32) rollback {
    out_base = book_base[key];
    out_quote = book_quote[key];
    let w = book_ticks[key];
    require out_base != NO_TOKEN else PairDoesNotExist;
    let lo = w / 4294967296;
    let hi = lo / 4294967296;
    let id = lo - hi * 4294967296;
    if id > 0 {
        out_bid = 1;
        out = id - 1;
    } else {
        out_bid = 0;
        out = 0;
    }
}

op book_key_for_index(index: u64) {
    let n = book_keys_len;
    require index < n else PairDoesNotExist;
    out_key = book_keys[index];
}

// create_pair(base, key): key the witness (see slice 9), pair_quote the
// base's quote token
op create_pair(base: address, key: bytes32) rollback {
    out_base = book_base[key];
    out_quote = book_quote[key];
    let w = book_ticks[key];
    require out_base == NO_TOKEN else PairAlreadyExists;
    out = 0;
    if !pre_t8 {
        let len = book_keys_len;
        // a full Vec: the push below is the reference's Fatal
        require len < 4294967295 else VecFull;
        out = len + 1;
    }
    book_base[key] = base;
    book_quote[key] = pair_quote;
    if pre_t4 {
        // before T4 the struct store loads word 4 and keeps its bytes no
        // field holds (above the id); from T4 it stores the word from zero
        let w4 = book_ticks[key];
        let low = w4 - (w4 / 18446744073709551616) * 18446744073709551616;
        let high = w4 - low;
        require high <= max_u256 - 18446744073709551615 else Unreachable;
        book_ticks[key] = high + 2147450880 + out * 4294967296;
    } else {
        book_ticks[key] = 2147450880 + out * 4294967296;
    }
    // push: the length read again and its + 1 stored; book_keys[n] := key
    // is np_dex_cp_push's (see slice 9)
    let n = book_keys_len;
    // Vec::push at u32::MAX elements: the reference's Fatal (the length's
    // read is checked 4: Panic(0x11) past u32)
    require n < 4294967295 else VecFull;
    book_keys_len = n + 1;
    out_quote = pair_quote;
    out_key = key;
}

// set_book_index(index, key): key is the abi's witness, book_keys[index]
// as np_dex_sbi_key peeks it (unmetered; zero past the length); the op
// reads the length and the element metered, as the reference, and the
// element is the key. The id's field (bytes 4..7 from the low end of word
// 4) is replaced, the word's other bytes kept.
op set_book_index(index: u64, key: bytes32) rollback {
    require kept else Unreachable;
    let n = book_keys_len;
    require index < n else PairDoesNotExist;
    require key == book_keys[index] else Unreachable;
    out_base = book_base[key];
    out_quote = book_quote[key];
    let w = book_ticks[key];
    require out_base != NO_TOKEN else PairDoesNotExist;
    let lo = w / 4294967296;
    let id = lo - (lo / 4294967296) * 4294967296;
    if id > 0 {
        require id - 1 == index else IndexAlreadySet;
    } else {
        // the field write loads word 4 again; its id bytes cleared, the
        // index + 1 (below 2^32: index < n, a u32) cannot carry past them
        let w2 = book_ticks[key];
        let lo2 = w2 / 4294967296;
        let kept_w = w2 - (lo2 - (lo2 / 4294967296) * 4294967296) * 4294967296;
        require kept_w <= max_u256 - (index + 1) * 4294967296 else Unreachable;
        book_ticks[key] = kept_w + (index + 1) * 4294967296;
    }
}

op books(key: bytes32) {
    out_base = book_base[key];
    out_quote = book_quote[key];
    let w = book_ticks[key];
    let hi = w / 65536;
    let b = w - hi * 65536;
    if b >= 32768 {
        out_bid = b + NEG16;
    } else {
        out_bid = b;
    }
    let a = hi - (hi / 65536) * 65536;
    if a >= 32768 {
        out = a + NEG16;
    } else {
        out = a;
    }
}

op tick_to_price(tick: u64) {
    // tick % 10 == 0 for the signed tick s: s + 32770 is a multiple of 10
    // too (32770 is), and for s < 0 (tick = s + 65536) s + 32770 = tick - 32766
    if !pre_t2 {
        if tick >= 32768 {
            let shifted = tick - 32766;
            require shifted == (shifted / 10) * 10 else InvalidTick;
        } else {
            require tick == (tick / 10) * 10 else InvalidTick;
        }
    }
    if tick >= 32768 {
        out = tick + 34464;
    } else {
        out = tick + 100000;
    }
}

// priceToTick(uint32) (mod.rs price_to_tick): from T2 a price not a
// multiple of TICK_SPACING is InvalidTick; outside MIN_PRICE..MAX_PRICE it
// is TickOutOfBounds((price as i32 - 100000) as i16): the 16 low bits of
// price - 100000 (price + 31072, as 2^17 is 0 mod 2^16), sign-extended.
op price_to_tick(price: u64) {
    let s = price + 31072;
    let t16 = s - (s / 65536) * 65536;
    let tw = t16 + (t16 / 32768) * NEG16;
    require price >= MIN_PRICE else TickOutOfBounds;
    require price <= MAX_PRICE else TickOutOfBounds;
    if !pre_t2 {
        require price == (price / 10) * 10 else InvalidTick;
    }
    if price >= PRICE_SCALE {
        out = price - PRICE_SCALE;
    } else {
        out = price + NEG_SCALE;
    }
}

op storage_credits_of(user: address) {
    out = dex_storage_credits[user];
}

op withdraw(user: address, token: address, amount: u256) {
    require kept else Unreachable;
    let bal = balances[user][token];
    require bal >= amount else InsufficientBalance;
    // sub_balance reads the balance again
    let cur = balances[user][token];
    balances[user][token] = cur - amount;
}

node account np_a_dex;
node slot book_base = 0 field 12 20;
node slot book_quote = 0 word 1 field 12 20;
node slot book_ticks = 0 word 4;
node slot balances = 2 checked 16;
node slot next_order_id = 3 checked 16;
node slot dex_storage_credits = 5 checked 8;
node slot book_keys_len = 4 checked 4;
node slot book_keys = 4 vec;
node ghost out;
node ghost out_base;
node ghost out_quote;
node ghost out_bid;
node ghost out_key;
node revert InvalidTick = 0xce8ef7fc;
node revert TickOutOfBounds = 0xb549f7dd (let tw);
node input kept host np_dex_keep metered;
node fork_before pre_t2 = T2;
node revert Unreachable = 0xdead0001;
node revert InsufficientBalance = 0xf4d678b8;
node abi_group PA_DEX else np_dex_rest;
node abi min_tick = 0xa1634b14 returns out word;
node abi max_tick = 0x6882a888 returns out word;
node abi tick_spacing = 0x46ca626b returns out word;
node abi price_scale = 0xc33f59d3 returns out word;
node abi min_order_amount = 0x40bf2aa4 returns out word;
node abi min_price = 0xad9f20a6 returns out word;
node abi max_price = 0x01c11d96 returns out word;
node abi get_next_order_id = 0x2a58b330 returns out word;
node abi balance_of = 0xf7888aec returns out word;
node abi books = 0x0c0dee70 returns out_base out_quote out_bid out;
node abi tick_to_price = 0x269a311d arg tick uint16 returns out;
node abi price_to_tick = 0x87b4e352 arg price uint32 returns out word;
node abi storage_credits_of = 0x4d65338b since T7 returns out word;
node abi book_index_for_key = 0x61285475 since T8 returns out_bid out;
node abi book_key_for_index = 0x3c047a7a arg index uint32 since T8 returns out_key word;
node revert PairDoesNotExist = 0xc5fc4bf4;
node revert IndexAlreadySet = 0x1918c05d;
node revert PairAlreadyExists = 0xc9bb25eb;
node revert VecFull = host np_dex_vec_full;
node input pair_key_at;
node input pair_quote;
node fork_before pre_t4 = T4;
node fork_before pre_t8 = T8;
node abi create_pair = 0x9ccb0744 witness key = pair_key_at host np_dex_cp_key mut returns out_key word;
node entry create_pair metered key = pair_key_at;
node emit create_pair host np_dex_cp_push;
node input book_key_at;
node abi set_book_index = 0xaecbd005 arg index uint32 witness key = book_key_at host np_dex_sbi_key mut since T8;
node abi withdraw = 0x08fab167 caller user mut arg amount uint128;
node emit withdraw host np_dex_wd_send;
