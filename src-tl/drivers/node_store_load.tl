// node_store_load.tl: test driver for node/store_load.tl (tests/store/
// datadir.sh): reads a node input on stdin as the node does (scripts/
// harness/tl-datadir node-input: an "L" sizing line, the genesis A/S lines,
// "F <state.kv>"), loads the alloc and then the store through state_full.tl's
// prestate_load_file (the store overrides the alloc), seals it, and prints
// block 0's root (the genesis file's alloc-only root), the root block 1
// runs on and the store's own full root.
//   node_store_load < node-input  ->  'store_load accounts=N slots=M
//       genesis_root=0x.. node_root=0x.. store_root=0x.. ms=T' (T: the F
//       load and the seal) open_ms=.. iter_ms=.. load_ms=.. seal_ms=..
//       (eng_open, the engine's slot iterators, the F load, the seal);
//       exit 1 when node_root differs from store_root,
//       3 when the load fails (code printed)

@legacy;

// the state stack's interface globals (as drivers/node_state_full.tl)
const IF_OK = 0;
const IF_UNAVAILABLE = 1;
const IF_INVALID = 2;
var if_nonce: u64;
var if_rec: u64;          // node/iface.tl's, which store/state.tl writes
var if_code: u64;
var if_code_len: u64;

var nl_path: u64;
var nl_w: [u8; 160] = "store_load accounts=| slots=| genesis_root=0x| node_root=0x| store_root=0x| ms=| fail | open_ms=| iter_ms=| load_ms=| seal_ms=|";
var nl_hex: [u8; 16] = "0123456789abcdef";

fn nl_say(k: u64) -> u64 {
    let base = bufaddr(nl_w);
    let i = 0;
    let c = 0;
    while c < k && i < 160 fuel 160 {
        if load8(base + i) == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while i < 160 && load8(base + i) != '|' fuel 160 {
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

fn nl_ms() -> u64 {
    let ts = arena_alloc(16);
    syscall6(228, 1, ts, 0, 0, 0, 0);
    return load64(ts) * 1000 + load64(ts + 8) / 1000000;
}

// the path after "F " up to the line's end, NUL-terminated
fn nl_get_path() -> u64 {
    skip_sp();
    let p = arena_alloc(4200);
    let n = 0;
    while ip < in_len && inb[ip] != '\n' && n < 4095 fuel 4096 {
        store8(p + n, inb[ip]);
        n = n + 1;
        ip = ip + 1;
    }
    store8(p + n, 0);
    return p;
}

fn main() -> u64 {
    read_in();
    let pa = arena_alloc(64);
    let pb = arena_alloc(64);
    let pc = arena_alloc(1048576);
    let g = arena_alloc(32);
    let a = arena_alloc(32);
    let b = arena_alloc(32);
    // the L line sizes the state before anything maps it
    let save = ip;
    if get_tag() == 'L' {
        let la = get_dec();
        let ls = get_dec();
        let lc = get_dec();
        let lb = get_dec();
        let lp = get_dec();
        prestate_config(la, ls, lc, lb, lp);
    } else {
        ip = save;
    }
    prestate_reset();
    let ms = 0;
    let fms = 0;
    while 1 fuel 100000000 {
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'A' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            let nonce = get_dec();
            let cl = get_hex(pc, 1048576);
            prestate_account(pa, pb, nonce, pc, cl);
        } else if tag == 'S' {
            get_hex(pa, 64);
            get_hex(pb, 64);
            get_hex(pc, 1048576);
            prestate_slot(pa, pb, pc);
        } else if tag == 'F' {
            nl_path = nl_get_path();
            let t0 = nl_ms();
            let e = prestate_load_file(nl_path);
            ms = ms + (nl_ms() - t0);
            fms = fms + (nl_ms() - t0);
            if e != 0 {
                nl_say(6);
                put_num(e);
                put('\n');
                flush();
                exit(3);
            }
        } else {
            skip_line();
        }
    }
    let t1 = nl_ms();
    prestate_reset();
    ms = ms + (nl_ms() - t1);
    state_genesis_root(g);
    state_root(a);
    if nl_path != 0 {
        sb_store_root(nl_path, b);
    }
    nl_say(0);
    put_num(sb_store_accounts());
    nl_say(1);
    put_num(sb_store_slots());
    nl_say(2);
    nl_hex32(g);
    nl_say(3);
    nl_hex32(a);
    nl_say(4);
    nl_hex32(b);
    nl_say(5);
    put_num(ms);
    nl_say(7);
    put_num(sb_store_ms_open());
    nl_say(8);
    put_num(sb_store_ms_iter());
    nl_say(9);
    put_num(fms);
    nl_say(10);
    put_num(ms - fms);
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
