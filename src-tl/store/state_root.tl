// State root from a full account listing (Ethereum's secure state trie:
// keccak(address) -> RLP[nonce, balance, storage_root, code_hash], each
// storage trie keccak(slot) -> RLP(minimal big-endian value), zero slots
// left out). Prefix sr_. Build after crypto/keccak.tl, crypto/keccak_f.tl,
// rlp.tl, store/mpt.tl.
//
//   sr_init()           once at startup (allocates; calls mpt_init)
//   sr_begin()          no allocation; exit 78 before sr_init
//   per account: sr_account(addr20, nonce, bal32, codehash32), optionally
//                sr_account_ext(cc32) (Tempo's TIP-1108 config commitment:
//                a fifth leaf item 0x00 || cc32 when cc32 is non-zero, as
//                alloy-trie's account extension), then sr_slot(slot32,
//                val32) for each of its storage slots
//                (or sr_storage_root(root32): its storage root, computed
//                elsewhere, instead of its slots)
//   sr_root(out32)
// Byte arguments are arena addresses (big-endian 32-byte words). Accounts
// may come in any order; a later listing of the same address wins.

var sr_ready: u64;
var sr_buf: u64;
var sr_mark: u64;
var sr_smark: u64;
var sr_open: u64;
var sr_ext: u64;     // 1: the open account has a commitment (sr_buf + 128)
var sr_sfix: u64;    // 1: the open account's storage root is given (sr_buf + 512)

// Startup only (a second call is a no-op).
fn sr_init() -> u64 {
    mpt_init();
    if sr_ready == 0 {
        sr_buf = arena_alloc(4096);
        sr_ready = 1;
    }
    return 0;
}

fn sr_begin() -> u64 {
    if sr_ready == 0 {
        exit(78);
    }
    sr_open = 0;
    sr_mark = mpt_mark();
    return 0;
}

// The account being listed: addr at sr_buf, nonce word at +32, balance at
// +64, code hash at +96.
fn sr_close() -> u64 {
    if sr_open == 0 {
        return 0;
    }
    sr_open = 0;
    let sroot = sr_buf + 512;
    if sr_sfix == 0 {
        mpt_root(sr_smark, sroot);
    }
    mpt_truncate(sr_smark);
    let pay = sr_buf + 1024;
    // the payload in sr_buf[1024..1536)
    let p = pay;
    p = p + rlp_put_uint_be_s(sr_buf, 1536, p - sr_buf, sr_buf + 32, 32);
    p = p + rlp_put_uint_be_s(sr_buf, 1536, p - sr_buf, sr_buf + 64, 32);
    p = p + rlp_put_bytes_s(sr_buf, 1536, p - sr_buf, sroot, 32);
    p = p + rlp_put_bytes_s(sr_buf, 1536, p - sr_buf, sr_buf + 96, 32);
    if sr_ext == 1 {
        store8(p, 0xa1);
        store8(p + 1, 0);
        rlp_copy(p + 2, sr_buf + 128, 32);
        p = p + 34;
    }
    let v = sr_buf + 2048;
    let l = mpt_wrap_s(sr_buf, 2560, 2048, pay, p - pay);
    st_keccak256(sr_buf, 20, sr_buf + 1536);
    mpt_put(sr_buf + 1536, 32, v, l);
    return 0;
}

fn sr_account(addr20: u64, nonce: u64, bal32: u64, codehash32: u64) -> u64 {
    sr_close();
    rlp_copy(sr_buf, addr20, 20);
    let i = 0;
    while i < 32 fuel 32 {
        store8(sr_buf + 32 + i, 0);
        i = i + 1;
    }
    rlp_wr_be_s(sr_buf, 64, 56, nonce, 8);
    rlp_copy(sr_buf + 64, bal32, 32);
    rlp_copy(sr_buf + 96, codehash32, 32);
    sr_ext = 0;
    sr_sfix = 0;
    sr_open = 1;
    sr_smark = mpt_mark();
    return 0;
}

// The open account's config commitment (zero: no extension).
fn sr_account_ext(cc32: u64) -> u64 {
    if sr_open == 0 {
        exit(77);
    }
    sr_ext = 0;
    let i = 0;
    while i < 32 fuel 32 {
        if load8(cc32 + i) != 0 {
            sr_ext = 1;
        }
        i = i + 1;
    }
    rlp_copy(sr_buf + 128, cc32, 32);
    return 0;
}

// The open account's storage root, instead of listing its slots (slots
// listed for it are then left out).
fn sr_storage_root(root32: u64) -> u64 {
    if sr_open == 0 {
        exit(77);
    }
    rlp_copy(sr_buf + 512, root32, 32);
    sr_sfix = 1;
    return 0;
}

fn sr_slot(slot32: u64, val32: u64) -> u64 {
    if sr_open == 0 {
        exit(77);
    }
    let v = sr_buf + 2560;
    let w = rlp_put_uint_be_s(sr_buf, 3072, 2560, val32, 32);
    if w == 1 && load8(v) == 0x80 {
        // zero: the slot is absent (a delete, so a zero listed after a
        // nonzero value of the same slot clears it)
        w = 0;
    }
    st_keccak256(slot32, 32, sr_buf + 3072);
    mpt_put(sr_buf + 3072, 32, v, w);
    return 0;
}

fn sr_root(out32: u64) -> u64 {
    sr_close();
    mpt_root(sr_mark, out32);
    mpt_truncate(sr_mark);
    return 0;
}

@legacy;
