// node_store_load.tl: test driver for node/store_load.tl (tests/store/
// datadir.sh): loads a datadir v1 store through sb_store_load into the
// node's state (node/state_full.tl prestate path), computes the state root
// the node holds and prints it beside the store's own root.
//   node_store_load <state.kv>  ->  'store_load accounts=N slots=M
//       node_root=0x.. store_root=0x..'; exit 1 when the roots differ

@legacy;

// the state stack's interface globals (as drivers/node_state_full.tl)
const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_code: u64;
var if_code_len: u64;

var nl_path: [u8; 4200];
var nl_w: [u8; 80] = "store_load accounts=| slots=| node_root=0x| store_root=0x|";
var nl_hex: [u8; 16] = "0123456789abcdef";

fn nl_say(k: u64) -> u64 {
    let base = bufaddr(nl_w);
    let i = 0;
    let c = 0;
    while c < k && i < 80 fuel 80 {
        if load8(base + i) == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while i < 80 && load8(base + i) != '|' fuel 80 {
        put(load8(base + i));
        i = i + 1;
    }
    return 0;
}

fn nl_hex32(p: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        put(nl_hex[load8(p + i) >> 4]);
        put(nl_hex[load8(p + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(2);
    }
    let n = argv(1, nl_path, 0, 4095);
    store8(bufaddr(nl_path) + n, 0);
    let a = arena_alloc(32);
    let b = arena_alloc(32);
    sb_store_config(bufaddr(nl_path));
    prestate_reset();
    let na = sb_store_load(bufaddr(nl_path));
    prestate_reset();
    state_root(a);
    sb_store_root(b);
    nl_say(0);
    put_num(na);
    nl_say(1);
    put_num(sb_store_slots());
    nl_say(2);
    nl_hex32(a);
    nl_say(3);
    nl_hex32(b);
    put('\n');
    flush();
    let i = 0;
    while i < 32 fuel 32 {
        if load8(a + i) != load8(b + i) {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}
