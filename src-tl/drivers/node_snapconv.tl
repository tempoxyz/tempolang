// State dump to follower snapshot (node lane): reads a whole state as text
// lines (and tempo's changeset static files for the preimages a hashed
// state lacks) and writes it as a node/snap.tl snapshot (TLSNAP02), so the
// follower can start at a block another node holds the state of ("U
// <path>"), not only at blocks it imported itself. Built with the
// follower's sources (scripts/node-follow/build.sh with
// DRIVER=src-tl/drivers/node_snapconv.tl, STATE_FILES=full); used by
// scripts/node-replay/bench-later.sh on a tempo datadir from a snapshot
// download.
//
// Lines (C, E, M, P before anything else; R before W):
//   C <chain id>               (default 4217)
//   E <epoch length>           (default 21600, presto's)
//   M <accounts> <slots> <codes> <code bytes>   slab sizes (store/state.tl
//                              st_config; 0 keeps a default)
//   P <preimages>              initial size of the preimage table (X / Z
//                              lines; it doubles when 3/4 full)
//   R <block hex>              the snapshot's block (debug_getRawBlock): its
//                              number, hash, state root and the fields the
//                              next block's header checks take
// Plain state (keys as they are):
//   A <address> <nonce> <balance> <code hash | ->   ("-": no code)
//   S <address> <slot> <value>   after its A line; zero values skipped
//   a <address> <balance> <nonce> <code>   an account with its code, in
//                              node/fetch.sh's A-line order (a genesis
//                              alloc: tests/node/snapconv/run.sh)
// Hashed state (tempo's storage v2 keeps no plain state: HashedAccounts
// and HashedStorages are keyed by keccak(address) and keccak(slot)); the
// preimages come from the changesets, which hold every address and slot
// ever written, plain:
//   X <path>                   an account-change-sets static file (reth
//                              NippyJar, uncompressed; its row offsets in
//                              <path>.off): every row's address (its first
//                              20 bytes) goes into the preimage table
//   Z <path>                   a storage-change-sets static file: every
//                              row's slot (bytes 20..52)
//   H <keccak(address)> <nonce> <balance> <code hash | ->
//   s <keccak(address)> <keccak(slot)> <value>   after its H line
// Both:
//   K <code>                   a code blob (keyed by its keccak)
//   W <path>                   rebuild every trie, check the state root
//                              against the R block's and write the
//                              snapshot to <path> (snap_write: <path>.tmp,
//                              then renamed)
// Numbers in hex take any length up to 32 bytes (right-aligned). Prints
//   preimages files=<n> rows=<n> distinct=<n>   (at the first H line)
//   snapconv <number> accounts=<n> slots=<n> codes=<distinct> us=<us>
//       root=0x<computed> root_ok=ok|bad
// then snap_write's "snapshot ..." line. Exit 0 written; 4 an unknown
// line; 5 a bad hex number; 7 a slot before its account; 8 a full slab
// (raise M); 9 the root does not match (nothing
// written); 10 the R line does not decode; 11 a write failed; 12 W before
// R; 13 a static file that cannot be read or is not as described; 14 a
// hashed key with no preimage (printed: "no_preimage 0x..").

var cv_w: [u8; 128] = "snapconv accounts slots codes us root root_ok ok bad preimages files rows distinct no_preimage ";
var cv_na: u64;
var cv_ns: u64;
var cv_nfiles: u64;
var cv_nrows: u64;
var cv_said: u64;
var cv_path: u64;      // arena 4096
var cv_stat: u64;      // arena 256
var cv_fb: u64;        // the file cv_read read, and its size
var cv_fsz: u64;
var cv_ob: u64;        // its .off file
var cv_osz: u64;
var cvp_tab: u64;           // preimage table: 64-byte entries, hash 32 | preimage 32
var cvp_cap: u64;
var cvp_n: u64;
var cvp_want: u64;

fn cv_word(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 128 {
        if cv_w[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while cv_w[i] != ' ' fuel 128 {
        put(cv_w[i]);
        i = i + 1;
    }
    return 0;
}

fn cv_kv(k: u64, v: u64) -> u64 {
    put(' ');
    cv_word(k);
    put('=');
    put_num(v);
    return 0;
}

// A hex number of up to 64 digits (an optional 0x, any length) into 32
// bytes at dst, right-aligned; "-" or "null" is keccak("") (no code).
fn cv_hex32(dst: u64) -> u64 {
    skip_sp();
    if hexv_ready == 0 {
        hexv_init();
    }
    if ip < in_len && (inb[ip] == '-' || inb[ip] == 'n') {
        while ip < in_len && inb[ip] != ' ' && inb[ip] != '\n' fuel 8 {
            ip = ip + 1;
        }
        st_cp32(dst, st_kempty);
        return 0;
    }
    if ip + 1 < in_len && inb[ip] == '0' && inb[ip + 1] == 'x' {
        ip = ip + 2;
    }
    let s = ip;
    while ip < in_len && inb[ip] != ' ' && inb[ip] != '\n' && inb[ip] != '\r' fuel 128 {
        ip = ip + 1;
    }
    let n = ip - s;
    if n > 64 {
        exit(5);
    }
    st_zero32(dst);
    let k = 0;
    while k < n fuel 64 {
        let v = hexv_t[inb[ip - 1 - k]];
        if v > 15 {
            exit(5);
        }
        let b = dst + 31 - k / 2;
        if k % 2 == 0 {
            store8(b, v);
        } else {
            store8(b, load8(b) | (v << 4));
        }
        k = k + 1;
    }
    return 0;
}

// The account record of a 20-byte address, 0 when none was loaded.
fn cv_acct(addr20: u64) -> u64 {
    st_akey(addr20);
    let h = st_probe(st_atab, st_acap, st_tmp, 32);
    return load64(st_atab + 8 * h);
}

fn cvp_init() -> u64 {
    if cvp_tab != 0 {
        return 0;
    }
    let want = cvp_want;
    if want == 0 {
        want = 1048576;
    }
    cvp_cap = st_pow2(2 * want);
    cvp_tab = mmap(64 * cvp_cap);
    return 0;
}

fn cvp_empty(e: u64) -> u64 {
    return load64(e) == 0 && load64(e + 8) == 0 && load64(e + 16) == 0 && load64(e + 24) == 0;
}

// Twice the slots, every entry moved over (the table is kept under 3/4
// full).
fn cvp_grow() -> u64 {
    let old = cvp_tab;
    let oc = cvp_cap;
    cvp_cap = 2 * oc;
    cvp_tab = mmap(64 * cvp_cap);
    let i = 0;
    while i < oc fuel 1099511627776 {
        let e = old + 64 * i;
        if cvp_empty(e) == 0 {
            let d = cvp_find(e);
            rlp_copy(d, e, 64);
        }
        i = i + 1;
    }
    syscall6(11, old, 64 * oc, 0, 0, 0, 0);
    return 0;
}

// The entry of hash h32: its slot (an empty one when absent).
fn cvp_find(h32: u64) -> u64 {
    let m = cvp_cap - 1;
    let i = load64(h32) & m;
    while 1 fuel 1099511627776 {
        let e = cvp_tab + 64 * i;
        if cvp_empty(e) == 1 {
            return e;
        }
        if st_eq(e, h32, 32) == 1 {
            return e;
        }
        i = (i + 1) & m;
    }
    return 0;
}

fn cvp_put(h32: u64, pre: u64, n: u64) -> u64 {
    let e = cvp_find(h32);
    if cvp_empty(e) == 1 {
        if 4 * (cvp_n + 1) > 3 * cvp_cap {
            cvp_grow();
            e = cvp_find(h32);
        }
        st_cp32(e, h32);
        rlp_copy(e + 32, pre, n);
        cvp_n = cvp_n + 1;
    }
    return 0;
}

// The preimage of h32 (address: its first 20 bytes); exits 14 when none.
fn cvp_get(h32: u64) -> u64 {
    let e = 0;
    if cvp_tab != 0 {
        e = cvp_find(h32);
    }
    if e == 0 || cvp_empty(e) == 1 {
        flush();
        cv_word(13);
        sn_root(h32);
        put('\n');
        flush();
        exit(14);
    }
    return e + 32;
}

// The path token of the current line into cv_path (NUL-terminated).
fn cv_get_path() -> u64 {
    skip_sp();
    let n = 0;
    while ip < in_len && inb[ip] != ' ' && inb[ip] != '\n' && inb[ip] != '\r' && n < 4000 fuel 4096 {
        store8(cv_path + n, inb[ip]);
        ip = ip + 1;
        n = n + 1;
    }
    store8(cv_path + n, 0);
    return n;
}

// The whole file at the NUL-terminated path p into fresh memory; its
// address (size in cv_fsz); exits 13 when it cannot be read.
fn cv_read(p: u64) -> u64 {
    let fd = syscall6(2, p, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        exit(13);
    }
    syscall6(5, fd, cv_stat, 0, 0, 0, 0);
    let size = load64(cv_stat + 48);
    let b = mmap(size + 8);
    let got = 0;
    while got < size fuel 1099511627776 {
        let r = syscall6(0, fd, b + got, size - got, 0, 0, 0);
        if slt(r, 0) == 1 {
            if r != wsub(0, 4) {
                break;
            }
        } else if r == 0 {
            break;
        } else {
            got = got + r;
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    if got != size {
        exit(13);
    }
    cv_fsz = size;
    return b;
}

// Offset i of the .off file (cv_ob: a width byte, then little-endian
// offsets of that width).
fn cv_off(w: u64, i: u64) -> u64 {
    let p = cv_ob + 1 + w * i;
    let v = 0;
    let k = w;
    while k > 0 fuel 8 {
        k = k - 1;
        v = (v << 8) | load8(p + k);
    }
    return v;
}

// X (slot 0) / Z (slot 1): every row's address or slot into the table.
fn cv_changesets(slot: u64, hk: u64) -> u64 {
    cvp_init();
    let n = cv_get_path();
    cv_fb = cv_read(cv_path);
    let dsz = cv_fsz;
    store8(cv_path + n, '.');
    store8(cv_path + n + 1, 'o');
    store8(cv_path + n + 2, 'f');
    store8(cv_path + n + 3, 'f');
    store8(cv_path + n + 4, 0);
    cv_ob = cv_read(cv_path);
    cv_osz = cv_fsz;
    let w = 8;
    if cv_osz > 0 {
        w = load8(cv_ob);
    }
    if w == 0 || w > 8 || (cv_osz > 0 && (cv_osz - 1) % w != 0) {
        exit(13);
    }
    let no = 0;
    if cv_osz > 0 {
        no = (cv_osz - 1) / w;
    }
    let need = 20;
    if slot == 1 {
        need = 52;
    }
    let i = 0;
    let last = 0;
    while i + 1 < no fuel 1099511627776 {
        let a = cv_off(w, i);
        let b = cv_off(w, i + 1);
        if b < a + need || b > dsz {
            exit(13);
        }
        if slot == 0 {
            st_keccak256(cv_fb + a, 20, hk);
            cvp_put(hk, cv_fb + a, 20);
        } else if last == 0 || st_eq(cv_fb + last + 20, cv_fb + a + 20, 32) == 0 {
            // a slot written in many blocks in a row is hashed once
            st_keccak256(cv_fb + a + 20, 32, hk);
            cvp_put(hk, cv_fb + a + 20, 32);
        }
        last = a;
        i = i + 1;
    }
    cv_nrows = cv_nrows + i;
    cv_nfiles = cv_nfiles + 1;
    syscall6(11, cv_fb, dsz + 8, 0, 0, 0, 0);
    syscall6(11, cv_ob, cv_osz + 8, 0, 0, 0, 0);
    return 0;
}

fn cv_slot(a: u64, slot32: u64, hslot32: u64, val32: u64) -> u64 {
    if a == 0 {
        exit(7);
    }
    if st_is_zero32(val32) == 0 {
        if st_load_slot(a, slot32, hslot32, val32) == 0 {
            exit(8);
        }
        cv_ns = cv_ns + 1;
    }
    return 0;
}

fn cv_account(addr20: u64, hk: u64, nonce: u64, bal: u64, ch: u64) -> u64 {
    if st_load_acct(addr20, hk, nonce, bal, ch) == 0 {
        exit(8);
    }
    cv_na = cv_na + 1;
    return 0;
}

fn main() -> u64 {
    hash_use_jit();
    tempo_schemas();
    raw = arena_alloc(RAW_CAP);
    tmp = arena_alloc(64);
    cv_path = arena_alloc(4096);
    cv_stat = arena_alloc(256);
    let pa = arena_alloc(64);
    let pb = arena_alloc(64);
    let pc = arena_alloc(64);
    let hk = arena_alloc(64);
    let h2 = arena_alloc(64);
    let code = arena_alloc(16777216);
    nfin_init();
    let chain = 4217;
    nfin_chain = chain;
    let epoch_len = 21600;
    fol_init();
    let inited = 0;
    let have_r = 0;
    let t0 = fol_now_us();
    while 1 fuel 1099511627776 {
        if fol_line() == 0 {
            break;
        }
        let tag = get_tag();
        if tag == 'C' {
            chain = get_dec();
            nfin_chain = chain;
        } else if tag == 'E' {
            epoch_len = get_dec();
        } else if tag == 'M' {
            let a = get_dec();
            let s = get_dec();
            let c = get_dec();
            st_config(a, s, c, get_dec());
        } else if tag == 'P' {
            cvp_want = get_dec();
        } else if tag == '#' {
            skip_line();
        } else {
            if inited == 0 {
                imp_init(chain);
                sf_init();
                inited = 1;
            }
            if tag == 'R' {
                let rawlen = get_hex(raw);
                pn = 1;
                codec_err = 0;
                let e = dec_field(K_STRUCT, S_BLOCK, 0, raw, raw + rawlen);
                if e != 0 || rd_end != raw + rawlen {
                    exit(10);
                }
                imp_seal(0);
                imp_advance(0);
                have_r = 1;
            } else if tag == 'A' {
                get_hex(pa);
                let nonce = get_dec();
                cv_hex32(pb);
                cv_hex32(pc);
                st_keccak256(pa, 20, hk);
                cv_account(pa, hk, nonce, pb, pc);
            } else if tag == 'S' {
                get_hex(pa);
                cv_hex32(pb);
                cv_hex32(pc);
                st_keccak256(pb, 32, hk);
                cv_slot(cv_acct(pa), pb, hk, pc);
            } else if tag == 'a' {
                get_hex(pa);
                cv_hex32(pb);
                let nonce = get_dec();
                let cl = get_hex(code);
                st_keccak256(code, cl, pc);
                if cl > 0 {
                    let d = st_load_code(pc, cl);
                    if d == 0 {
                        exit(8);
                    }
                    rlp_copy(d, code, cl);
                }
                st_keccak256(pa, 20, hk);
                cv_account(pa, hk, nonce, pb, pc);
            } else if tag == 'X' {
                cv_changesets(0, hk);
            } else if tag == 'Z' {
                cv_changesets(1, hk);
            } else if tag == 'H' {
                if cv_said == 0 {
                    cv_said = 1;
                    cv_word(9);
                    cv_kv(10, cv_nfiles);
                    cv_kv(11, cv_nrows);
                    cv_kv(12, cvp_n);
                    put('\n');
                    flush();
                }
                cv_hex32(hk);
                let nonce = get_dec();
                cv_hex32(pb);
                cv_hex32(pc);
                cv_account(cvp_get(hk), hk, nonce, pb, pc);
            } else if tag == 's' {
                cv_hex32(h2);
                cv_hex32(hk);
                cv_hex32(pc);
                let a = cv_acct(cvp_get(h2));
                cv_slot(a, cvp_get(hk), hk, pc);
            } else if tag == 'K' {
                let cl = get_hex(code);
                st_keccak256(code, cl, hk);
                let d = st_load_code(hk, cl);
                if d == 0 {
                    exit(8);
                }
                rlp_copy(d, code, cl);
            } else if tag == 'W' {
                if have_r == 0 {
                    exit(12);
                }
                snap_get_path(0);
                sf_gen = 0;
                st_load_done(imp_p_number);
                let root = hk + 32;
                state_root(root);
                let ok = st_eq(root, imp_p_state_root, 32);
                cv_word(0);
                put(' ');
                put_num(imp_p_number);
                cv_kv(1, cv_na);
                cv_kv(2, cv_ns);
                cv_kv(3, st_cn);
                cv_kv(4, fol_now_us() - t0);
                sn_root(root);
                put(' ');
                cv_word(6);
                put('=');
                if ok == 1 {
                    cv_word(7);
                } else {
                    cv_word(8);
                }
                put('\n');
                flush();
                if ok == 0 {
                    exit(9);
                }
                if snap_write(epoch_len) != 0 {
                    exit(11);
                }
                flush();
            } else {
                exit(4);
            }
        }
    }
    flush();
    return 0;
}
@legacy;
