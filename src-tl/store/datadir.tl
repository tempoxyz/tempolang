// datadir.tl: tempolang's datadir v1 (Store Format 2, design
// /home/hand/design/DATADIR.md, thread a2afb516) over the disk engine's API
// (store/eng.tl, prefix eng_, thread 528f4af6). Prefix dd_. It never touches
// the engine's tables: everything goes through eng_*.
//
// What it owns:
//   - genesis.sh lines (src-tl/node/genesis.sh G -) on stdin -> the engine's
//     bulk load, with the alloc-only state root computed from the genesis
//     alone (store/state_root.tl);
//   - the TEMPOSB v1 state-bloat dump reader (crates/state-bloat/src/format.rs
//     rules), validated by a header walk (pread, 40 bytes per block) before
//     the store is touched, then streamed with 16 MiB reads;
//   - Rust tempo's import semantics (crates/state-bloat/src/import.rs): every
//     dump address must be a genesis account, zero values are skipped, the
//     genesis storage is fed after the dump (so a genesis slot wins over a
//     the numerically larger value wins a key that both the genesis and the
//     dump hold (RUST_SEMANTICS.md 3.1: reth's ETL merge keeps the larger
//     CompactU256), done here with a hash table of the genesis slots; equal
//     keys inside the dump are the engine's bulk dedupe (eng_bulk_finish must
//     keep the larger value too; generated dumps never repeat a key), and the
//     block-0 header keeps the alloc-only root;
//   - regenesis (bin/tempo/src/regenesis.rs): each synced account's account
//     and whole storage replaced by the new genesis's, O(changes);
//   - reth's 'db state --format json' output (storage v2, hashed state:
//     hashed slot keys in hashed order), byte for byte;
//   - the Meta bytes handed to the engine (DD_META_LEN):
//       0 "TLDDMET1" | 8 format (2) | 16 chain id | 24 alloc-only root (32)
//       | 56 dump entries imported (non-zero) | 64 dump pairs | 72 dump bytes
//       | 80 flags (1 bloat imported, 2 regenesis synced accounts)
//       | 88 genesis accounts | 96 genesis slots; integers u64 big-endian
//       (node/store_load.tl sizes the state tables from 56, 88 and 96). The full
//       (alloc + bloat) root is the engine's eng_root.
// Build after rt.tl, crypto/keccak*.tl, rlp.tl, store/mpt.tl,
// store/state_root.tl and the engine (store/eng.tl and its deps).

@legacy;

const DD_FORMAT = 2;
const DD_META_LEN = 104;
const DD_IN_CAP = 1073741824;
const DD_CODE_CAP = 16777216;
const DD_SET_CAP = 1048576;
const DD_RBUF = 16777216;
const DD_GEN_SET = 1;
const DD_GEN_SR = 2;
const DD_GEN_BULK = 4;
const DD_GEN_GS = 8;
const DD_GS_E = 96;          // used 8 | addr 24 | slot 32 | value 32

var dd_ready: u64;
var dd_in: u64;
var dd_in_len: u64;
var dd_ip: u64;
var dd_code: u64;
var dd_set: u64;
var dd_set_n: u64;
var dd_a: u64;
var dd_b: u64;
var dd_s: u64;
var dd_v: u64;
var dd_h: u64;
var dd_cur: u64;
var dd_acc: u64;
var dd_k: u64;
var dd_hk: u64;
var dd_meta: u64;
var dd_aroot: u64;
var dd_root: u64;
var dd_x: u64;
var dd_kempty: u64;
var dd_ts: u64;
var dd_lim: u64;
var dd_chain: u64;
var dd_gaccts: u64;
var dd_gslots: u64;
var dd_t0: u64;
var dd_e: u64;
var dd_gs: u64;
var dd_gs_cap: u64;
var dd_gs_n: u64;
var dd_gs_hits: u64;

var dd_msgs: [u8; 1100] = "cannot read stdin|genesis lines: storage of an address that is not the account before it|cannot open state dump|truncated state dump header|invalid state dump magic|unsupported state dump version|unsupported state dump flags|empty state dump block|truncated state dump entry|empty state dump|state bloat references account missing from genesis:|store open failed, rc|store holds an incomplete import (rerun init-from-binary-dump)|genesis account is missing from --chain alloc:|bad hex|store meta missing or not Store Format 2|malformed line|warning: synced account state root differs from --chain genesis state root|bad argument|";

fn dd_init() -> u64 {
    if dd_ready == 1 {
        return 0;
    }
    sr_init();
    dd_code = mmap(DD_CODE_CAP);
    dd_set = mmap(DD_SET_CAP * 32);
    dd_a = arena_alloc(32);
    dd_b = arena_alloc(32);
    dd_s = arena_alloc(32);
    dd_v = arena_alloc(32);
    dd_h = arena_alloc(32);
    dd_cur = arena_alloc(32);
    dd_acc = arena_alloc(160);
    dd_k = arena_alloc(32);
    dd_hk = arena_alloc(32);
    dd_meta = arena_alloc(4096);
    dd_aroot = arena_alloc(32);
    dd_root = arena_alloc(32);
    dd_x = arena_alloc(8192);
    dd_e = arena_alloc(2048);
    dd_kempty = arena_alloc(32);
    dd_ts = arena_alloc(16);
    dd_lim = arena_alloc(64);
    st_keccak256(dd_x, 0, dd_kempty);
    dd_ready = 1;
    return 0;
}

// ---- small helpers ----

fn dd_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn dd_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

fn dd_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn dd_cmp(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x < y {
            return 1;
        }
        if x > y {
            return 2;
        }
        i = i + 1;
    }
    return 0;
}

fn dd_z32(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16) | load64(p + 24)) == 0 {
        return 1;
    }
    return 0;
}

fn dd_hash(p: u64, n: u64) -> u64 {
    let h = 14695981039346656037;
    let i = 0;
    while i < n fuel 4294967296 {
        h = wmul(h ^ load8(p + i), 1099511628211);
        i = i + 1;
    }
    return h ^ (h >> 29);
}

fn dd_be64(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

fn dd_get_be64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn dd_now_ms() -> u64 {
    syscall6(228, 1, dd_ts, 0, 0, 0, 0);
    return load64(dd_ts) * 1000 + load64(dd_ts + 8) / 1000000;
}

// ---- messages (stderr) ----

@total fn dd_emsg(k: u64) -> u64 {
    let base = bufaddr(dd_msgs);
    let i = 0;
    let c = 0;
    while c < k && i < 1100 fuel 1100 {
        if load8(base + i) == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    let j = i;
    while j < 1100 && load8(base + j) != '|' fuel 1100 {
        j = j + 1;
    }
    if j < i {
        return 0;
    }
    syscall6(1, 2, bufaddr(dd_pfx), 12, 0, 0, 0);
    syscall6(1, 2, base + i, j - i, 0, 0, 0);
    return 0;
}

var dd_pfx: [u8; 16] = "tl-datadir: \n";

@total fn dd_enl() -> u64 {
    syscall6(1, 2, bufaddr(dd_pfx) + 12, 1, 0, 0, 0);
    return 0;
}

@total fn dd_fail(k: u64, code: u64) -> u64 {
    flush();
    dd_emsg(k);
    dd_enl();
    exit(code);
    return 0;
}

var dd_hexd: [u8; 16] = "0123456789abcdef";

fn dd_ehex(p: u64, n: u64) -> u64 {
    let i = 0;
    store8(dd_e, ' ');
    store8(dd_e + 1, '0');
    store8(dd_e + 2, 'x');
    while i < n && i < 1000 fuel 1000 {
        store8(dd_e + 3 + 2 * i, dd_hexd[load8(p + i) >> 4]);
        store8(dd_e + 4 + 2 * i, dd_hexd[load8(p + i) & 15]);
        i = i + 1;
    }
    syscall6(1, 2, dd_e, 3 + 2 * i, 0, 0, 0);
    return 0;
}

fn dd_fail_hex(k: u64, p: u64, n: u64, code: u64) -> u64 {
    flush();
    dd_emsg(k);
    dd_ehex(p, n);
    dd_enl();
    exit(code);
    return 0;
}

fn dd_fail_num(k: u64, v: u64, code: u64) -> u64 {
    flush();
    dd_emsg(k);
    store8(dd_x, ' ');
    let n = 0;
    let x = v;
    let i = 0;
    while i < 20 fuel 20 {
        store8(dd_x + 40 - i, '0' + x % 10);
        x = x / 10;
        i = i + 1;
        if x == 0 {
            break;
        }
    }
    syscall6(1, 2, dd_x, 1, 0, 0, 0);
    syscall6(1, 2, dd_x + 41 - i, i, 0, 0, 0);
    dd_enl();
    exit(code);
    return n;
}

// ---- stdout ----

fn dd_put_hex(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        put(dd_hexd[load8(p + i) >> 4]);
        put(dd_hexd[load8(p + i) & 15]);
        i = i + 1;
    }
    return 0;
}

fn dd_put0x(p: u64, n: u64) -> u64 {
    put('0');
    put('x');
    return dd_put_hex(p, n);
}

@total fn dd_put_ms(ms: u64) -> u64 {
    put_num(ms / 1000);
    put('.');
    put('0' + (ms / 100) % 10);
    put('0' + (ms / 10) % 10);
    put('0' + ms % 10);
    return 0;
}

// '~' prints as a double quote
fn dd_say(tab: u64, cap: u64, k: u64) -> u64 {
    let i = 0;
    let c = 0;
    while c < k && i < cap fuel 65536 {
        if load8(tab + i) == '|' {
            c = c + 1;
        }
        i = i + 1;
    }
    while i < cap && load8(tab + i) != '|' fuel 65536 {
        let ch = load8(tab + i);
        if ch == '~' {
            put(34);
        } else {
            put(ch);
        }
        i = i + 1;
    }
    return 0;
}

var dd_kw: [u8; 400] = " accounts=| slots=| chain=| alloc_root=| root=| seconds=| blocks=| pairs=| entries=| bytes=| entries_per_s=| peak_rss_kib=| synced=| format=| flags=| meta_accounts=| genesis_slots=| genesis_collisions=|";

fn dd_kv(k: u64) -> u64 {
    return dd_say(bufaddr(dd_kw), 400, k);
}

// ---- stdin: genesis.sh lines ----

fn dd_read_stdin() -> u64 {
    dd_in = mmap(DD_IN_CAP);
    dd_in_len = 0;
    let k = 0;
    while k < 1073741824 fuel 1073741825 {
        k = k + 1;
        let r = syscall6(0, 0, dd_in + dd_in_len, DD_IN_CAP - dd_in_len, 0, 0, 0);
        if r == 0 {
            break;
        }
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                dd_fail(0, 2);
            }
        } else {
            dd_in_len = dd_in_len + r;
            if dd_in_len == DD_IN_CAP {
                dd_fail(0, 2);
            }
        }
    }
    return dd_in_len;
}

@total fn dd_hexv(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 16;
}

fn dd_sp() -> u64 {
    while dd_ip < dd_in_len && load8(dd_in + dd_ip) == ' ' fuel 4294967296 {
        dd_ip = dd_ip + 1;
    }
    return 0;
}

fn dd_eol() -> u64 {
    while dd_ip < dd_in_len && load8(dd_in + dd_ip) != '\n' fuel 4294967296 {
        dd_ip = dd_ip + 1;
    }
    if dd_ip < dd_in_len {
        dd_ip = dd_ip + 1;
    }
    return 0;
}

// The token at ip, past any 0x: start in dd_lim[0], end in dd_lim[8].
fn dd_tok() -> u64 {
    dd_sp();
    if dd_ip + 1 < dd_in_len && load8(dd_in + dd_ip) == '0' && load8(dd_in + dd_ip + 1) == 'x' {
        dd_ip = dd_ip + 2;
    }
    let s = dd_ip;
    while dd_ip < dd_in_len fuel 4294967296 {
        let c = load8(dd_in + dd_ip);
        if c == ' ' || c == '\n' {
            break;
        }
        dd_ip = dd_ip + 1;
    }
    store64(dd_lim, s);
    store64(dd_lim + 8, dd_ip);
    return dd_ip - s;
}

// Hex digits src[s..e) right-aligned into dst[0..n) (zero padded).
fn dd_hex_fixed(src: u64, s: u64, e: u64, dst: u64, n: u64) -> u64 {
    if e - s > 2 * n {
        dd_fail(14, 5);
    }
    dd_zero(dst, n);
    let j = n;
    let p = e;
    while p > s fuel 4294967296 {
        let lo = dd_hexv(load8(src + p - 1));
        let hi = 0;
        if lo > 15 {
            dd_fail(14, 5);
        }
        p = p - 1;
        if p > s {
            hi = dd_hexv(load8(src + p - 1));
            if hi > 15 {
                dd_fail(14, 5);
            }
            p = p - 1;
        }
        j = j - 1;
        store8(dst + j, hi * 16 + lo);
    }
    return 0;
}

fn dd_tok_fixed(dst: u64, n: u64) -> u64 {
    dd_tok();
    return dd_hex_fixed(dd_in, load64(dd_lim), load64(dd_lim + 8), dst, n);
}

fn dd_tok_bytes(dst: u64, cap: u64) -> u64 {
    let d = dd_tok();
    if d % 2 != 0 || d / 2 > cap {
        dd_fail(14, 5);
    }
    let s = load64(dd_lim);
    let i = 0;
    while i < d / 2 fuel 4294967296 {
        let hi = dd_hexv(load8(dd_in + s + 2 * i));
        let lo = dd_hexv(load8(dd_in + s + 2 * i + 1));
        if hi > 15 || lo > 15 {
            dd_fail(14, 5);
        }
        store8(dst + i, hi * 16 + lo);
        i = i + 1;
    }
    return d / 2;
}

fn dd_tok_dec() -> u64 {
    dd_tok();
    let s = load64(dd_lim);
    let e = load64(dd_lim + 8);
    if e == s {
        dd_fail(16, 5);
    }
    let v = 0;
    let p = s;
    while p < e fuel 64 {
        let c = load8(dd_in + p);
        if c < '0' || c > '9' {
            dd_fail(16, 5);
        }
        v = v * 10 + (c - '0');
        p = p + 1;
    }
    return v;
}

// ---- the genesis account set: address -> offset of its A line ----

fn dd_set_slot(addr: u64) -> u64 {
    let m = DD_SET_CAP - 1;
    let i = dd_hash(addr, 20) & m;
    let k = 0;
    while k < DD_SET_CAP fuel 1048577 {
        let e = dd_set + i * 32;
        if load64(e + 24) == 0 {
            return e;
        }
        if dd_eq(e, addr, 20) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(60);
    return 0;
}

fn dd_set_put(addr: u64, off: u64) -> u64 {
    let e = dd_set_slot(addr);
    if load64(e + 24) == 0 {
        if dd_set_n * 4 >= DD_SET_CAP * 3 {
            exit(60);
        }
        dd_set_n = dd_set_n + 1;
        dd_cp(e, addr, 20);
    }
    store64(e + 24, off + 1);
    return 0;
}

fn dd_set_mark_storage(addr: u64) -> u64 {
    let e = dd_set_slot(addr);
    if load64(e + 24) != 0 {
        store8(e + 20, 1);
    }
    return 0;
}

// 1 when addr is a genesis account with genesis storage
fn dd_set_has_storage(addr: u64) -> u64 {
    let e = dd_set_slot(addr);
    if load64(e + 24) == 0 {
        return 0;
    }
    return load8(e + 20);
}

// ---- the genesis slot table (import's collision rule) ----

fn dd_gs_hash(addr: u64, slot: u64) -> u64 {
    let h = load64(slot) ^ wmul(load64(slot + 8), 11400714819323198485);
    h = h ^ wmul(load64(slot + 16) ^ load64(slot + 24), 14029467366897019727);
    h = h ^ wmul(load64(addr) ^ load64(addr + 12), 1609587929392839161);
    return h ^ (h >> 31);
}

fn dd_gs_alloc(n: u64) -> u64 {
    let cap = 1024;
    while cap < n * 2 fuel 64 {
        cap = cap * 2;
    }
    dd_gs = mmap(cap * DD_GS_E);
    dd_gs_cap = cap;
    dd_gs_n = 0;
    dd_gs_hits = 0;
    return 0;
}

// The entry of (addr, slot); a new one when create = 1; 0 when absent.
fn dd_gs_find(addr: u64, slot: u64, create: u64) -> u64 {
    let m = dd_gs_cap - 1;
    let i = dd_gs_hash(addr, slot) & m;
    let k = 0;
    while k < dd_gs_cap fuel 4294967296 {
        let e = dd_gs + i * DD_GS_E;
        if load64(e) == 0 {
            if create == 0 {
                return 0;
            }
            if dd_gs_n * 4 >= dd_gs_cap * 3 {
                exit(60);
            }
            store64(e, 1);
            dd_cp(e + 8, addr, 20);
            dd_cp(e + 32, slot, 32);
            dd_gs_n = dd_gs_n + 1;
            return e;
        }
        if dd_eq(e + 32, slot, 32) == 1 && dd_eq(e + 8, addr, 20) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(60);
    return 0;
}

// The offset + 1 of addr's A line, 0 when it is not a genesis account.
fn dd_set_get(addr: u64) -> u64 {
    return load64(dd_set_slot(addr) + 24);
}

// Parses the A line at dd_ip (past the tag) into dd_a, dd_b, nonce
// (returned), code (dd_code, length in dd_lim[16]) and its hash (dd_h).
fn dd_parse_a() -> u64 {
    dd_tok_fixed(dd_a, 20);
    dd_tok_fixed(dd_b, 32);
    let nonce = dd_tok_dec();
    let cl = dd_tok_bytes(dd_code, DD_CODE_CAP);
    st_keccak256(dd_code, cl, dd_h);
    store64(dd_lim + 16, cl);
    return nonce;
}

// One pass over the genesis.sh lines in dd_in. mode: DD_GEN_SET records the
// account set, DD_GEN_SR lists every account and slot into state_root.tl
// (alloc-only root into dd_aroot), DD_GEN_BULK feeds the engine's bulk load.
fn dd_gen(mode: u64) -> u64 {
    if (mode & DD_GEN_SR) != 0 {
        sr_begin();
    }
    dd_ip = 0;
    dd_gaccts = 0;
    dd_gslots = 0;
    let open = 0;
    while dd_ip < dd_in_len fuel 4294967296 {
        let ls = dd_ip;
        let c = load8(dd_in + dd_ip);
        if c == 'C' {
            dd_ip = dd_ip + 1;
            dd_chain = dd_tok_dec();
        } else if c == 'A' {
            dd_ip = dd_ip + 1;
            let nonce = dd_parse_a();
            let cl = load64(dd_lim + 16);
            dd_cp(dd_cur, dd_a, 20);
            open = 1;
            if (mode & DD_GEN_SET) != 0 {
                dd_set_put(dd_a, ls);
            }
            if (mode & DD_GEN_SR) != 0 {
                sr_account(dd_a, nonce, dd_b, dd_h);
            }
            if (mode & DD_GEN_BULK) != 0 {
                if cl > 0 {
                    eng_bulk_code(dd_h, dd_code, cl);
                }
                eng_bulk_account(dd_a, nonce, dd_b, dd_h, 0);
            }
            dd_gaccts = dd_gaccts + 1;
        } else if c == 'S' {
            dd_ip = dd_ip + 1;
            dd_tok_fixed(dd_a, 20);
            dd_tok_fixed(dd_s, 32);
            dd_tok_fixed(dd_v, 32);
            if open == 0 || dd_eq(dd_a, dd_cur, 20) == 0 {
                dd_fail(1, 5);
            }
            if (mode & DD_GEN_SR) != 0 {
                sr_slot(dd_s, dd_v);
            }
            if (mode & DD_GEN_GS) != 0 && dd_z32(dd_v) == 0 {
                dd_set_mark_storage(dd_a);
                let g = dd_gs_find(dd_a, dd_s, 1);
                if dd_cmp(dd_v, g + 64, 32) == 2 {
                    dd_cp(g + 64, dd_v, 32);
                }
            }
            if (mode & DD_GEN_BULK) != 0 && dd_gs != 0 && dd_z32(dd_v) == 0 {
                // the larger of the genesis and dump values (import)
                let g = dd_gs_find(dd_a, dd_s, 0);
                if g != 0 {
                    dd_cp(dd_v, g + 64, 32);
                }
            }
            if (mode & DD_GEN_BULK) != 0 {
                eng_bulk_slot(dd_a, dd_s, dd_v);
            }
            dd_gslots = dd_gslots + 1;
        }
        dd_eol();
    }
    if (mode & DD_GEN_SR) != 0 {
        sr_root(dd_aroot);
    }
    return dd_gaccts;
}

// ---- meta ----

fn dd_meta_build(entries: u64, pairs: u64, bytes: u64, flags: u64) -> u64 {
    dd_zero(dd_meta, DD_META_LEN);
    dd_cp(dd_meta, bufaddr(dd_mmagic), 8);
    dd_be64(dd_meta + 8, DD_FORMAT);
    dd_be64(dd_meta + 16, dd_chain);
    dd_cp(dd_meta + 24, dd_aroot, 32);
    dd_be64(dd_meta + 56, entries);
    dd_be64(dd_meta + 64, pairs);
    dd_be64(dd_meta + 72, bytes);
    dd_be64(dd_meta + 80, flags);
    dd_be64(dd_meta + 88, dd_gaccts);
    dd_be64(dd_meta + 96, dd_gslots);
    return DD_META_LEN;
}

var dd_mmagic: [u8; 8] = "TLDDMET1";

// ---- engine sizing ----
// The engine's kv geometry (page pool) is fixed by the first eng_open or
// eng_bulk_begin of a process. eng_open gets DD_OPEN_RAM_MIB; a bulk load
// (init, import) sizes its pool from eng_config_ram: dd_bulk_config sets it
// (import: the tool's ram argument, TL_DATADIR_RAM_MIB in tl-datadir,
// default 8192 MiB as eng_bench) and the 256 MiB log, and reserves the arena
// for the pool and the page table (eng_bench's formula). It must run before
// the process's first arena_alloc.
const DD_OPEN_RAM_MIB = 1024;
const DD_BULK_RAM_MIB = 8192;

fn dd_bulk_config(ram_mib: u64, entries: u64) -> u64 {
    if ram_mib == 0 {
        ram_mib = DD_BULK_RAM_MIB;
    }
    let disk = (entries * 1024 + 256 * 1048576 + 8388608) / 4096 + 8192;
    arena_reserve(1073741824 + 2 * ram_mib * 128 * 4096 + disk * 64 + 536870912);
    eng_config(0, 256);
    eng_config_ram(ram_mib);
    return 0;
}

// Opens the store and reads its meta into dd_meta; exits on failure.
fn dd_open(path: u64) -> u64 {
    let rc = eng_open(path, DD_OPEN_RAM_MIB);
    if rc == 5 {
        dd_fail(12, 4);
    }
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    let n = eng_meta(dd_meta);
    if n < DD_META_LEN || dd_eq(dd_meta, bufaddr(dd_mmagic), 8) == 0 || dd_get_be64(dd_meta + 8) != DD_FORMAT {
        dd_fail(15, 4);
    }
    return 0;
}

// ---- init ----

fn dd_cmd_init(path: u64) -> u64 {
    dd_bulk_config(DD_OPEN_RAM_MIB, 1048576);
    dd_init();
    let t0 = dd_now_ms();
    dd_read_stdin();
    // count first (bulk sizing), then one pass: alloc root + bulk load
    dd_gen(0);
    eng_bulk_begin(path, dd_gslots + 1);
    dd_gen(DD_GEN_SR | DD_GEN_BULK);
    dd_meta_build(0, 0, 0, 0);
    let rc = eng_bulk_finish(dd_meta, DD_META_LEN, dd_root);
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_close();
    put('i');
    put('n');
    put('i');
    put('t');
    dd_kv(0);
    put_num(dd_gaccts);
    dd_kv(1);
    put_num(dd_gslots);
    dd_kv(2);
    put_num(dd_chain);
    dd_kv(3);
    dd_put0x(dd_aroot, 32);
    dd_kv(4);
    dd_put0x(dd_root, 32);
    dd_kv(5);
    dd_put_ms(dd_now_ms() - t0);
    put('\n');
    flush();
    return 0;
}

// ---- TEMPOSB v1 ----

var dd_sbmagic: [u8; 8] = "TEMPOSB";

fn dd_pread(fd: u64, buf: u64, n: u64, off: u64) -> u64 {
    let k = 0;
    while k < n fuel 4294967296 {
        let r = syscall6(17, fd, buf + k, n - k, off + k, 0, 0);
        if r == 0 {
            return k;
        }
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                return k;
            }
        } else {
            k = k + r;
        }
    }
    return k;
}

fn dd_check_header(h: u64) -> u64 {
    if dd_eq(h, bufaddr(dd_sbmagic), 8) == 0 {
        dd_fail(4, 3);
    }
    if load8(h + 8) != 0 || load8(h + 9) != 1 {
        dd_fail(5, 3);
    }
    if load8(h + 10) != 0 || load8(h + 11) != 0 {
        dd_fail(6, 3);
    }
    let pairs = dd_get_be64(h + 32);
    if pairs == 0 {
        dd_fail(7, 3);
    }
    if dd_set_get(h + 12) == 0 {
        dd_fail_hex(10, h + 12, 20, 3);
    }
    return pairs;
}

// Walks every block header (pread) and checks the whole dump as
// format.rs's read_dump and import.rs's account check would, before
// anything is written. Returns the pair count; blocks in dd_lim[24].
fn dd_sb_validate(fd: u64, size: u64) -> u64 {
    let off = 0;
    let pairs = 0;
    let blocks = 0;
    while off < size fuel 4294967296 {
        if size - off < 40 {
            dd_fail(3, 3);
        }
        if dd_pread(fd, dd_x, 40, off) != 40 {
            dd_fail(3, 3);
        }
        let p = dd_check_header(dd_x);
        off = off + 40;
        if p > (size - off) / 64 {
            dd_fail(8, 3);
        }
        off = off + p * 64;
        pairs = pairs + p;
        blocks = blocks + 1;
    }
    if blocks == 0 {
        dd_fail(9, 3);
    }
    store64(dd_lim + 24, blocks);
    return pairs;
}

var dd_rb: u64;
var dd_rpos: u64;
var dd_rend: u64;
var dd_rfd: u64;

// At least n bytes at dd_rb + dd_rpos (moves the tail down and reads more).
fn dd_fill(n: u64) -> u64 {
    if dd_rend - dd_rpos >= n {
        return 1;
    }
    let left = dd_rend - dd_rpos;
    if dd_rpos > 0 {
        let i = 0;
        while i < left fuel 4294967296 {
            store8(dd_rb + i, load8(dd_rb + dd_rpos + i));
            i = i + 1;
        }
        dd_rpos = 0;
        dd_rend = left;
    }
    while dd_rend < n fuel 4294967296 {
        let r = syscall6(0, dd_rfd, dd_rb + dd_rend, DD_RBUF - dd_rend, 0, 0, 0);
        if r == 0 {
            return 0;
        }
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                return 0;
            }
        } else {
            dd_rend = dd_rend + r;
        }
    }
    return 1;
}

// ---- keys the dump repeats (RUST_SEMANTICS.md 3.1) ----
// Rust's ETL keeps the numerically larger value of a key the dump repeats;
// the engine's bulk keeps the last put. While streaming, a blocked Bloom
// filter (DD_BF_BITS bits per pair, 6 bits in one 64-byte block) flags each
// non-genesis key that may have been put before, and the flagged keys go to
// an exact table (dd_dk, DD_GS_E entries). When any key is flagged, a second
// pass over the dump raises each flagged key's value to its largest and puts
// it again after the stream, so the engine's last put is the largest value
// (false positives put their one value again). Generated dumps repeat no key:
// the second pass then costs one more read of the dump and a lookup per pair
// for the filter's false positives (about 0.1%).

const DD_BF_BITS = 16;

var dd_bf: u64;
var dd_bf_mask: u64;
var dd_dk: u64;
var dd_dk_cap: u64;
var dd_dk_n: u64;

fn dd_dk_alloc(cap: u64) -> u64 {
    dd_dk = mmap(cap * DD_GS_E);
    dd_dk_cap = cap;
    dd_dk_n = 0;
    return 0;
}

fn dd_bf_alloc(pairs: u64) -> u64 {
    let blocks = 1024;
    while blocks * 512 < pairs * DD_BF_BITS fuel 64 {
        blocks = blocks * 2;
    }
    dd_bf = mmap(blocks * 64);
    dd_bf_mask = blocks - 1;
    dd_dk_alloc(1024);
    return 0;
}

// Adds (addr, slot) to the filter; 1 when it may have been added before.
fn dd_bf_add(addr: u64, slot: u64) -> u64 {
    let h = dd_gs_hash(addr, slot);
    let b = dd_bf + (h & dd_bf_mask) * 64;
    let g = wmul(h ^ (h >> 29), 13787848793156543929);
    let seen = 1;
    let i = 0;
    while i < 6 fuel 8 {
        let bit = (g >> (55 - 9 * i)) & 511;
        let w = b + (bit >> 6) * 8;
        let m = 1 << (bit & 63);
        let x = load64(w);
        if (x & m) == 0 {
            seen = 0;
            store64(w, x | m);
        }
        i = i + 1;
    }
    return seen;
}

fn dd_dk_grow() -> u64 {
    let old = dd_dk;
    let oc = dd_dk_cap;
    dd_dk_alloc(oc * 2);
    let i = 0;
    while i < oc fuel 4294967296 {
        let e = old + i * DD_GS_E;
        if load64(e) != 0 {
            let n = dd_dk_find(e + 8, e + 32, 1);
            dd_cp(n + 64, e + 64, 32);
        }
        i = i + 1;
    }
    syscall6(11, old, oc * DD_GS_E, 0, 0, 0, 0);
    return 0;
}

// The flagged entry of (addr, slot); a new one when create = 1; 0 when absent.
fn dd_dk_find(addr: u64, slot: u64, create: u64) -> u64 {
    if create == 1 && dd_dk_n * 4 >= dd_dk_cap * 3 {
        dd_dk_grow();
    }
    let m = dd_dk_cap - 1;
    let i = dd_gs_hash(addr, slot) & m;
    let k = 0;
    while k < dd_dk_cap fuel 4294967296 {
        let e = dd_dk + i * DD_GS_E;
        if load64(e) == 0 {
            if create == 0 {
                return 0;
            }
            store64(e, 1);
            dd_cp(e + 8, addr, 20);
            dd_cp(e + 32, slot, 32);
            dd_dk_n = dd_dk_n + 1;
            return e;
        }
        if dd_eq(e + 32, slot, 32) == 1 && dd_eq(e + 8, addr, 20) == 1 {
            return e;
        }
        i = (i + 1) & m;
        k = k + 1;
    }
    exit(60);
    return 0;
}

// The second pass: each flagged key's largest dump value, put again.
fn dd_sb_redo(fd: u64) -> u64 {
    if dd_dk_n == 0 {
        return 0;
    }
    syscall6(8, fd, 0, 0, 0, 0, 0);
    dd_rfd = fd;
    dd_rpos = 0;
    dd_rend = 0;
    while dd_fill(1) == 1 fuel 4294967296 {
        if dd_fill(40) == 0 {
            dd_fail(3, 3);
        }
        let h = dd_rb + dd_rpos;
        let left = dd_check_header(h);
        dd_cp(dd_cur, h + 12, 20);
        dd_rpos = dd_rpos + 40;
        while left > 0 fuel 4294967296 {
            if dd_fill(64) == 0 {
                dd_fail(8, 3);
            }
            let k = (dd_rend - dd_rpos) / 64;
            if k > left {
                k = left;
            }
            let p = dd_rb + dd_rpos;
            let e = p + k * 64;
            while p < e fuel 4294967296 {
                if dd_z32(p + 32) == 0 {
                    let f = dd_dk_find(dd_cur, p, 0);
                    if f != 0 {
                        if dd_cmp(p + 32, f + 64, 32) == 2 {
                            dd_cp(f + 64, p + 32, 32);
                        }
                    }
                }
                p = p + 64;
            }
            dd_rpos = dd_rpos + k * 64;
            left = left - k;
        }
    }
    let i = 0;
    while i < dd_dk_cap fuel 4294967296 {
        let f = dd_dk + i * DD_GS_E;
        if load64(f) != 0 {
            eng_bulk_slot(f + 8, f + 32, f + 64);
        }
        i = i + 1;
    }
    return dd_dk_n;
}

// Streams the (validated) dump into eng_bulk_slot; returns non-zero entries.
fn dd_sb_stream(fd: u64) -> u64 {
    if dd_rb == 0 {
        dd_rb = mmap(DD_RBUF);
    }
    dd_rfd = fd;
    dd_rpos = 0;
    dd_rend = 0;
    let entries = 0;
    while dd_fill(1) == 1 fuel 4294967296 {
        if dd_fill(40) == 0 {
            dd_fail(3, 3);
        }
        let h = dd_rb + dd_rpos;
        let left = dd_check_header(h);
        dd_cp(dd_cur, h + 12, 20);
        let gst = dd_set_has_storage(dd_cur);
        dd_rpos = dd_rpos + 40;
        while left > 0 fuel 4294967296 {
            if dd_fill(64) == 0 {
                dd_fail(8, 3);
            }
            let k = (dd_rend - dd_rpos) / 64;
            if k > left {
                k = left;
            }
            let p = dd_rb + dd_rpos;
            let e = p + k * 64;
            while p < e fuel 4294967296 {
                if dd_z32(p + 32) == 0 {
                    entries = entries + 1;
                    let g = 0;
                    if gst == 1 {
                        g = dd_gs_find(dd_cur, p, 0);
                    }
                    if g == 0 {
                        eng_bulk_slot(dd_cur, p, p + 32);
                        if dd_bf_add(dd_cur, p) == 1 {
                            dd_dk_find(dd_cur, p, 1);
                        }
                    } else {
                        dd_gs_hits = dd_gs_hits + 1;
                        if dd_cmp(p + 32, g + 64, 32) == 2 {
                            dd_cp(g + 64, p + 32, 32);
                        }
                    }
                }
                p = p + 64;
            }
            dd_rpos = dd_rpos + k * 64;
            left = left - k;
        }
    }
    return entries;
}

fn dd_peak_rss_kib() -> u64 {
    let fd = syscall6(2, bufaddr(dd_procst), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let n = syscall6(0, fd, dd_x, 8000, 0, 0, 0);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if slt(n, 1) == 1 {
        return 0;
    }
    let i = 0;
    while i + 6 < n fuel 8000 {
        if dd_eq(dd_x + i, bufaddr(dd_hwm), 6) == 1 {
            let p = i + 6;
            let v = 0;
            while p < n fuel 64 {
                let c = load8(dd_x + p);
                if c >= '0' && c <= '9' {
                    v = v * 10 + (c - '0');
                } else if c != ' ' && c != 9 {
                    break;
                }
                p = p + 1;
            }
            return v;
        }
        i = i + 1;
    }
    return 0;
}

var dd_procst: [u8; 24] = "/proc/self/status";
var dd_kredo: [u8; 8] = " redo=";

fn dd_puts(s: u64) -> u64 {
    while load8(s) != 0 fuel 4096 {
        put(load8(s));
        s = s + 1;
    }
    return 0;
}

var dd_kflag: [u8; 16] = " flagged=";
var dd_hwm: [u8; 8] = "VmHWM:";

fn dd_cmd_import(path: u64, dump: u64, ram_mib: u64) -> u64 {
    // size the arena from the dump (64 B per entry) before any allocation
    let sfd = syscall6(2, dump, 0, 0, 0, 0, 0);
    let est = 0;
    if slt(sfd, 0) == 0 {
        let st = mmap(4096);
        syscall6(5, sfd, st, 0, 0, 0, 0);
        est = load64(st + 48) / 64;
        syscall6(3, sfd, 0, 0, 0, 0, 0);
    }
    dd_bulk_config(ram_mib, est + 1048576);
    dd_init();
    let t0 = dd_now_ms();
    dd_read_stdin();
    dd_gen(0);
    dd_gs_alloc(dd_gslots + 1);
    dd_gen(DD_GEN_SET | DD_GEN_GS);
    let fd = syscall6(2, dump, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        dd_fail(2, 3);
    }
    syscall6(5, fd, dd_x, 0, 0, 0, 0);
    let size = load64(dd_x + 48);
    let pairs = dd_sb_validate(fd, size);
    let blocks = load64(dd_lim + 24);
    let t1 = dd_now_ms();
    eng_bulk_begin(path, pairs + dd_gslots + 1);
    dd_bf_alloc(pairs);
    let entries = dd_sb_stream(fd);
    let t15 = dd_now_ms();
    let flagged = dd_sb_redo(fd);
    syscall6(3, fd, 0, 0, 0, 0, 0);
    let t2 = dd_now_ms();
    // genesis after the dump (import.rs appends genesis storage after it)
    dd_gen(DD_GEN_SR | DD_GEN_BULK);
    dd_meta_build(entries, pairs, size, 1);
    let rc = eng_bulk_finish(dd_meta, DD_META_LEN, dd_root);
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_close();
    let t3 = dd_now_ms();
    let ms = t3 - t0;
    put('i');
    put('m');
    put('p');
    put('o');
    put('r');
    put('t');
    dd_kv(6);
    put_num(blocks);
    dd_kv(7);
    put_num(pairs);
    dd_kv(8);
    put_num(entries);
    dd_kv(9);
    put_num(size);
    dd_kv(5);
    dd_put_ms(ms);
    dd_kv(10);
    if ms == 0 {
        ms = 1;
    }
    put_num(entries * 1000 / ms);
    dd_kv(17);
    put_num(dd_gs_hits);
    dd_kv(11);
    put_num(dd_peak_rss_kib());
    dd_kv(3);
    dd_put0x(dd_aroot, 32);
    dd_kv(4);
    dd_put0x(dd_root, 32);
    put('\n');
    put('i');
    put('m');
    put('p');
    put('o');
    put('r');
    put('t');
    put('_');
    put('m');
    put('s');
    put(' ');
    put('v');
    put('a');
    put('l');
    put('i');
    put('d');
    put('a');
    put('t');
    put('e');
    put('=');
    put_num(t1 - t0);
    put(' ');
    put('s');
    put('t');
    put('r');
    put('e');
    put('a');
    put('m');
    put('=');
    put_num(t15 - t1);
    dd_puts(bufaddr(dd_kredo));
    put_num(t2 - t15);
    dd_puts(bufaddr(dd_kflag));
    put_num(flagged);
    put(' ');
    put('f');
    put('i');
    put('n');
    put('i');
    put('s');
    put('h');
    put('=');
    put_num(t3 - t2);
    put('\n');
    flush();
    return 0;
}

// ---- regenesis ----

// addrs: n packed 20-byte addresses (sorted and deduplicated here).
fn dd_cmd_regenesis(path: u64, addrs: u64, n: u64) -> u64 {
    dd_init();
    dd_read_stdin();
    // sort + dedup (insertion sort; a handful of addresses)
    let i = 1;
    while i < n fuel 4096 {
        dd_cp(dd_k, addrs + i * 20, 20);
        let j = i;
        while j > 0 fuel 4096 {
            if dd_cmp(addrs + (j - 1) * 20, dd_k, 20) != 2 {
                break;
            }
            dd_cp(addrs + j * 20, addrs + (j - 1) * 20, 20);
            j = j - 1;
        }
        dd_cp(addrs + j * 20, dd_k, 20);
        i = i + 1;
    }
    let m = 0;
    i = 0;
    while i < n fuel 4096 {
        if m == 0 || dd_eq(addrs + (m - 1) * 20, addrs + i * 20, 20) == 0 {
            dd_cp(addrs + m * 20, addrs + i * 20, 20);
            m = m + 1;
        }
        i = i + 1;
    }
    dd_gen(DD_GEN_SET | DD_GEN_SR);
    // every account must be in the new alloc (before any write)
    i = 0;
    while i < m fuel 4096 {
        if dd_set_get(addrs + i * 20) == 0 {
            dd_fail_hex(13, addrs + i * 20, 20, 3);
        }
        i = i + 1;
    }
    dd_open(path);
    let flags = dd_get_be64(dd_meta + 80);
    let entries = dd_get_be64(dd_meta + 56);
    let pairs = dd_get_be64(dd_meta + 64);
    let bytes = dd_get_be64(dd_meta + 72);
    i = 0;
    while i < m fuel 4096 {
        let a = addrs + i * 20;
        dd_ip = dd_set_get(a) - 1;
        dd_ip = dd_ip + 1;
        let nonce = dd_parse_a();
        let cl = load64(dd_lim + 16);
        eng_del_account(a);
        if cl > 0 {
            eng_put_code(dd_h, dd_code, cl);
        }
        eng_put_account(a, nonce, dd_b, dd_h, 0);
        dd_eol();
        while dd_ip < dd_in_len && load8(dd_in + dd_ip) == 'S' fuel 4294967296 {
            dd_ip = dd_ip + 1;
            dd_tok_fixed(dd_s, 20);
            dd_tok_fixed(dd_s, 32);
            dd_tok_fixed(dd_v, 32);
            if dd_z32(dd_v) == 0 {
                eng_put_slot(a, dd_s, dd_v);
            }
            dd_eol();
        }
        i = i + 1;
    }
    if m > 0 {
        flags = flags | 2;
    }
    dd_meta_build(entries, pairs, bytes, flags);
    eng_set_meta(dd_meta, DD_META_LEN);
    let rc = eng_commit(0);
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_root(dd_root);
    eng_close();
    if m > 0 && dd_eq(dd_root, dd_aroot, 32) == 0 {
        dd_emsg(17);
        dd_enl();
    }
    put('r');
    put('e');
    put('g');
    put('e');
    put('n');
    put('e');
    put('s');
    put('i');
    put('s');
    dd_kv(12);
    put_num(m);
    dd_kv(3);
    dd_put0x(dd_aroot, 32);
    dd_kv(4);
    dd_put0x(dd_root, 32);
    put('\n');
    flush();
    return 0;
}

// ---- reads ----

// EIP-55 checksummed 0x address (alloy's Address Display).
fn dd_put_addr_cs(addr: u64) -> u64 {
    let i = 0;
    while i < 20 fuel 20 {
        store8(dd_x + 2 * i, dd_hexd[load8(addr + i) >> 4]);
        store8(dd_x + 2 * i + 1, dd_hexd[load8(addr + i) & 15]);
        i = i + 1;
    }
    st_keccak256(dd_x, 40, dd_hk);
    put('0');
    put('x');
    i = 0;
    while i < 40 fuel 40 {
        let c = load8(dd_x + i);
        let hb = load8(dd_hk + i / 2);
        let nib = hb & 15;
        if i % 2 == 0 {
            nib = hb >> 4;
        }
        if c >= 'a' && nib >= 8 {
            c = c - 32;
        }
        put(c);
        i = i + 1;
    }
    return 0;
}

// U256 (32 bytes big-endian) in decimal.
fn dd_put_u256(p: u64) -> u64 {
    let l = dd_x + 1024;
    let g = dd_x + 1200;
    let i = 0;
    while i < 8 fuel 8 {
        let w = 0;
        let j = 0;
        while j < 4 fuel 4 {
            w = (w << 8) | load8(p + 4 * i + j);
            j = j + 1;
        }
        store64(l + 8 * i, w);
        i = i + 1;
    }
    let ng = 0;
    while ng < 12 fuel 12 {
        let rem = 0;
        let nz = 0;
        i = 0;
        while i < 8 fuel 8 {
            let cur = rem * 4294967296 + load64(l + 8 * i);
            store64(l + 8 * i, cur / 1000000000);
            rem = cur % 1000000000;
            if load64(l + 8 * i) != 0 {
                nz = 1;
            }
            i = i + 1;
        }
        store64(g + 8 * ng, rem);
        ng = ng + 1;
        if nz == 0 {
            break;
        }
    }
    put_num(load64(g + 8 * (ng - 1)));
    let k = ng - 1;
    while k > 0 fuel 12 {
        k = k - 1;
        let v = load64(g + 8 * k);
        let d = 100000000;
        while d > 0 fuel 9 {
            put('0' + (v / d) % 10);
            d = d / 10;
        }
    }
    return 0;
}

var dd_js: [u8; 400] = "{\n  ~account~: |null,\n|{\n    ~balance~: ~|~,\n    ~code_hash~: |,\n    ~nonce~: |\n  },\n|  ~address~: ~|~,\n  ~block~: null,\n  ~storage~: |[]\n}\n|[\n|    {\n      ~key~: ~|~,\n      ~value~: ~|~\n    }|,\n|\n  ]\n}\n|null|";

fn dd_j(k: u64) -> u64 {
    return dd_say(bufaddr(dd_js), 400, k);
}

fn dd_parse_addr_str(s: u64, dst: u64) -> u64 {
    let p = 0;
    if load8(s) == '0' && (load8(s + 1) == 'x' || load8(s + 1) == 'X') {
        p = 2;
    }
    let e = p;
    while e < 4000 && load8(s + e) != 0 fuel 4096 {
        e = e + 1;
    }
    if e < p || e - p != 40 {
        dd_fail(18, 2);
    }
    return dd_hex_fixed(s, p, e, dst, 20);
}

// reth 'db state <addr> --format json --limit N' on a storage-v2 (hashed
// state) database: HashedAccounts + HashedStorages walk, so storage keys are
// keccak(slot), in that order.
fn dd_cmd_db_state(path: u64, addr_s: u64, limit: u64) -> u64 {
    dd_init();
    dd_parse_addr_str(addr_s, dd_a);
    dd_open(path);
    let found = eng_account(dd_a, dd_acc);
    dd_j(0);
    if found == 0 {
        dd_j(1);
    } else {
        dd_j(2);
        dd_put_u256(dd_acc + 8);
        dd_j(3);
        if dd_z32(dd_acc + 40) == 1 || dd_eq(dd_acc + 40, dd_kempty, 32) == 1 {
            dd_j(15);
        } else {
            put(34);
            dd_put0x(dd_acc + 40, 32);
            put(34);
        }
        dd_j(4);
        put_num(load64(dd_acc));
        dd_j(5);
    }
    dd_j(6);
    dd_put_addr_cs(dd_a);
    dd_j(7);
    eng_slots_iter(dd_a);
    let n = 0;
    while eng_next(dd_s, dd_v) == 1 fuel 4294967296 {
        if dd_z32(dd_v) == 0 {
            if n == 0 {
                dd_j(9);
            } else {
                dd_j(13);
            }
            st_keccak256(dd_s, 32, dd_hk);
            dd_j(10);
            dd_put0x(dd_hk, 32);
            dd_j(11);
            dd_put0x(dd_v, 32);
            dd_j(12);
            n = n + 1;
        }
        if n >= limit {
            break;
        }
    }
    if n == 0 {
        dd_j(8);
    } else {
        dd_j(14);
    }
    flush();
    eng_close();
    return n;
}

// 'A 0xaddr bal nonce 0xcode' (genesis.sh's account line)
fn dd_put_a_line(addr: u64, acc: u64) -> u64 {
    put('A');
    put(' ');
    dd_put0x(addr, 20);
    put(' ');
    dd_put_hex(acc + 8, 32);
    put(' ');
    put_num(load64(acc));
    put(' ');
    put('0');
    put('x');
    if dd_eq(acc + 40, dd_kempty, 32) == 0 && dd_z32(acc + 40) == 0 {
        // eng_code: len + 1, 0 when absent (nothing copied past the cap)
        let l = eng_code(acc + 40, dd_code, DD_CODE_CAP);
        if l == 0 || l > DD_CODE_CAP + 1 {
            dd_fail_hex(15, acc + 40, 32, 4);
        }
        dd_put_hex(dd_code, l - 1);
    }
    put('\n');
    return 0;
}

fn dd_put_s_lines(addr: u64, limit: u64) -> u64 {
    eng_slots_iter(addr);
    let n = 0;
    while n < limit && eng_next(dd_s, dd_v) == 1 fuel 4294967296 {
        put('S');
        put(' ');
        dd_put0x(addr, 20);
        put(' ');
        dd_put_hex(dd_s, 32);
        put(' ');
        dd_put_hex(dd_v, 32);
        put('\n');
        n = n + 1;
    }
    return n;
}

fn dd_cmd_dump_lines(path: u64) -> u64 {
    dd_init();
    dd_open(path);
    put('C');
    put(' ');
    put_num(dd_get_be64(dd_meta + 16));
    put('\n');
    eng_accounts_iter();
    while eng_next_account(dd_k, dd_acc) == 1 fuel 4294967296 {
        dd_cp(dd_cur, dd_k, 20);
        dd_put_a_line(dd_cur, dd_acc);
        dd_put_s_lines(dd_cur, 18446744073709551615);
    }
    flush();
    eng_close();
    return 0;
}

fn dd_cmd_get_account(path: u64, addr_s: u64) -> u64 {
    dd_init();
    dd_parse_addr_str(addr_s, dd_a);
    dd_open(path);
    if eng_account(dd_a, dd_acc) == 0 {
        flush();
        return 1;
    }
    dd_put_a_line(dd_a, dd_acc);
    flush();
    eng_close();
    return 0;
}

fn dd_cmd_slots(path: u64, addr_s: u64, limit: u64) -> u64 {
    dd_init();
    dd_parse_addr_str(addr_s, dd_a);
    dd_open(path);
    dd_put_s_lines(dd_a, limit);
    flush();
    eng_close();
    return 0;
}

fn dd_cmd_meta(path: u64) -> u64 {
    dd_init();
    dd_open(path);
    eng_root(dd_root);
    put('m');
    put('e');
    put('t');
    put('a');
    dd_kv(13);
    put_num(dd_get_be64(dd_meta + 8));
    dd_kv(2);
    put_num(dd_get_be64(dd_meta + 16));
    dd_kv(3);
    dd_put0x(dd_meta + 24, 32);
    dd_kv(4);
    dd_put0x(dd_root, 32);
    dd_kv(8);
    put_num(dd_get_be64(dd_meta + 56));
    dd_kv(7);
    put_num(dd_get_be64(dd_meta + 64));
    dd_kv(9);
    put_num(dd_get_be64(dd_meta + 72));
    dd_kv(14);
    put_num(dd_get_be64(dd_meta + 80));
    dd_kv(15);
    put_num(dd_get_be64(dd_meta + 88));
    dd_kv(16);
    put_num(dd_get_be64(dd_meta + 96));
    put('\n');
    flush();
    eng_close();
    return 0;
}

// put-lines: stdin 'A addr bal nonce code' / 'S addr slot value' /
// 'D addr' (delete the account and its storage) -> staged engine writes,
// then one eng_commit(block). Prints the new root.
fn dd_cmd_put_lines(path: u64, block: u64) -> u64 {
    dd_init();
    dd_read_stdin();
    dd_open(path);
    dd_ip = 0;
    let n = 0;
    while dd_ip < dd_in_len fuel 4294967296 {
        let c = load8(dd_in + dd_ip);
        if c == 'A' {
            dd_ip = dd_ip + 1;
            let nonce = dd_parse_a();
            let cl = load64(dd_lim + 16);
            if cl > 0 {
                eng_put_code(dd_h, dd_code, cl);
            }
            eng_put_account(dd_a, nonce, dd_b, dd_h, 0);
            n = n + 1;
        } else if c == 'S' {
            dd_ip = dd_ip + 1;
            dd_tok_fixed(dd_a, 20);
            dd_tok_fixed(dd_s, 32);
            dd_tok_fixed(dd_v, 32);
            eng_put_slot(dd_a, dd_s, dd_v);
            n = n + 1;
        } else if c == 'D' {
            dd_ip = dd_ip + 1;
            dd_tok_fixed(dd_a, 20);
            eng_del_account(dd_a);
            n = n + 1;
        }
        dd_eol();
    }
    let rc = eng_commit(block);
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_root(dd_root);
    eng_close();
    put('p');
    put('u');
    put('t');
    put(' ');
    put('n');
    put('=');
    put_num(n);
    dd_kv(4);
    dd_put0x(dd_root, 32);
    put('\n');
    flush();
    return 0;
}

// set-meta: replaces the meta's alloc-only root and chain id from the
// genesis.sh lines on stdin (what a genesis.json swap without account sync
// changes), keeping the import fields.
fn dd_cmd_set_meta(path: u64) -> u64 {
    dd_init();
    dd_read_stdin();
    dd_gen(DD_GEN_SR);
    dd_open(path);
    dd_meta_build(dd_get_be64(dd_meta + 56), dd_get_be64(dd_meta + 64), dd_get_be64(dd_meta + 72), dd_get_be64(dd_meta + 80));
    eng_set_meta(dd_meta, DD_META_LEN);
    let rc = eng_commit(0);
    if rc != 0 {
        dd_fail_num(11, rc, 4);
    }
    eng_close();
    return dd_cmd_meta(path);
}

// alloc-root: the alloc-only root of the genesis.sh lines on stdin.
fn dd_cmd_alloc_root() -> u64 {
    dd_init();
    dd_read_stdin();
    dd_gen(DD_GEN_SR);
    dd_put0x(dd_aroot, 32);
    put('\n');
    flush();
    return 0;
}
