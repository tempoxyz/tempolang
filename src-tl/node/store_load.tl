// store_load.tl: the node's start-up load of a tempolang datadir v1 store
// (D/tempolang/state.kv, Store Format 2; design DATADIR.md, thread a2afb516).
// node-input ends with 'F <path>'; val_glue's F handler (thread bd6a828f)
// reads the first 8 bytes and, when they are not "TEMPOSB\0" (a raw dump),
// calls sb_store_load(path), which walks the store through the disk
// engine's API (store/eng.tl, prefix eng_; until it lands the TEST-ONLY
// store/drivers/eng_mem_stub.tl) and feeds every account, its code and its
// non-zero slots through the node's prestate path (node/state_full.tl's
// prestate_account / prestate_slot; the F reader's per-entry functions
// replace them once bd6a828f names them). The node then builds its tries in
// memory as for genesis lines (RAM-bound; v1).
//
//   sb_store_load(path) -> accounts loaded; exits 91 when the store does
//       not open (rc in the message) and 92 for an account whose code the
//       store lacks
//   sb_store_root(dst32): the store's full (alloc + bloat) root, which block
//       1's parent-root check uses (val_glue's block-0 parent-root alias)
//   sb_store_slots() -> slots loaded by the last sb_store_load
//
// Gap: an account's config commitment (eng_account's last 32 bytes) is not
// passed on: prestate_account has no parameter for it and genesis accounts
// carry none today.
// Build after node/state_full.tl (and its deps) and the engine.

@legacy;

const SB_CODE_CAP = 16777216;
const SB_STORE_RAM_MIB = 2048;

var sb_ready: u64;
var sb_code: u64;
var sb_addr: u64;
var sb_acc: u64;
var sb_key: u64;
var sb_val: u64;
var sb_empty: u64;
var sb_nslots: u64;
var sb_msg: [u8; 48] = "store_load: store open failed, rc  \n";

fn sb_init() -> u64 {
    if sb_ready == 1 {
        return 0;
    }
    sb_code = mmap(SB_CODE_CAP);
    sb_addr = arena_alloc(32);
    sb_acc = arena_alloc(128);
    sb_key = arena_alloc(32);
    sb_val = arena_alloc(32);
    sb_empty = arena_alloc(32);
    st_keccak256(sb_code, 0, sb_empty);
    sb_ready = 1;
    return 0;
}

fn sb_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn sb_is_empty_code(h: u64) -> u64 {
    let z = 1;
    let e = 1;
    let i = 0;
    while i < 32 fuel 32 {
        if load8(h + i) != 0 {
            z = 0;
        }
        if load8(h + i) != load8(sb_empty + i) {
            e = 0;
        }
        i = i + 1;
    }
    return z | e;
}

fn sb_store_load(path: u64) -> u64 {
    sb_init();
    let rc = eng_open(path, SB_STORE_RAM_MIB);
    if rc != 0 {
        store8(bufaddr(sb_msg) + 34, '0' + rc % 10);
        syscall6(1, 2, bufaddr(sb_msg), 36, 0, 0, 0);
        exit(91);
    }
    let n = 0;
    sb_nslots = 0;
    eng_accounts_iter();
    while eng_next_account(sb_addr, sb_acc) == 1 fuel 4294967296 {
        let cl = 0;
        if sb_is_empty_code(sb_acc + 40) == 0 {
            cl = eng_code(sb_acc + 40, sb_code, SB_CODE_CAP);
            if cl == ENG_NONE {
                exit(92);
            }
        }
        prestate_account(sb_addr, sb_acc + 8, sb_be64(sb_acc), sb_code, cl);
        n = n + 1;
        eng_slots_iter(sb_addr);
        while eng_next(sb_key, sb_val) == 1 fuel 4294967296 {
            prestate_slot(sb_addr, sb_key, sb_val);
            sb_nslots = sb_nslots + 1;
        }
    }
    return n;
}

fn sb_store_root(dst: u64) -> u64 {
    return eng_root(dst);
}

fn sb_store_slots() -> u64 {
    return sb_nslots;
}
