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
// hashed key with no preimage (printed: "no_preimage 0x.."); 15 an MDBX
// file ("T") not as described.
//
// Or, instead of the H / s / K lines (and before X / Z):
//   T <mdbx.dat> [workers]     the hashed tables read from tempo's MDBX
//                              file itself (below, at tm_open)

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
    return st_aent(h);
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


// --- T: tempo's MDBX read directly (no "db list", no text lines) ---
// T <mdbx.dat> [workers] maps tempo's database file read-only and walks
// its HashedAccounts, HashedStorages and Bytecodes b-trees (libmdbx's
// on-disk format: 20-byte page headers, 8-byte nodes, DUPSORT values in
// sub-pages or nested trees, large values on overflow pages; reth's
// Compact encodings). Every hashed key goes into a table first; X / Z
// lines after T only record their files, and at W workers hash the
// changeset rows (a row range each) and write the preimage of each key
// the table holds (a shared mapping: two rows of one key write the same
// bytes). Then accounts, slots and codes load in table order, as the
// H / s / K lines of the same tables would (state-lines.sh), so the
// snapshot is byte for byte the same (tests/node/snapconv). Prints
//   mdbx accounts=<n> slots=<n> codes=<n> keys=<n> us=<us>   (after T)
//   preimages files=<n> rows=<n> found=<n> us=<us>           (at W)
// Exit 15: the file is not as described (an unknown page or node, a
// value that does not decode).

var tm_w: [u8; 112] = "mdbx accounts slots codes keys us preimages files rows found HashedAccounts HashedStorages Bytecodes ";
const TM_MAXF = 4096;
const TM_MAXW = 64;
const TM_B = 256;
var tm_on: u64;
var tm_b: u64;             // the file, mapped
var tm_np: u64;            // its pages
var tm_ps: u64;            // page size
var tm_tr: u64;            // the trees (accounts, storages, codes): 64 bytes each
var tm_nw: u64;
var tm_mode: u64;
var tm_cur: u64;           // the current account (mode 4)
var tm_hk: u64;            // scratch
var tm_code: u64;
var tm_na: u64;
var tm_ns: u64;
var tm_ncc: u64;           // accounts with a config commitment (account-ext)
var tk_tab: u64;           // hashed keys: 64-byte entries, hash 32 | preimage 32
var tk_fl: u64;            // per entry: 0 empty, 1 a key, 2 its preimage written
var tk_cap: u64;
var tk_n: u64;
var tm_nf: u64;            // the changeset files
var tm_fb: [u64; 4096];
var tm_fo: [u64; 4096];    // its .off mapping
var tm_fw: [u64; 4096];    // offset width
var tm_fr: [u64; 4096];    // rows
var tm_fs: [u64; 4096];    // 0 accounts, 1 storages
var tm_pid: [u64; 64];

fn tm_word(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 112 {
        if tm_w[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while tm_w[i] != ' ' fuel 112 {
        put(tm_w[i]);
        i = i + 1;
    }
    return 0;
}

fn tm_kv(k: u64, v: u64) -> u64 {
    put(' ');
    tm_word(k);
    put('=');
    put_num(v);
    return 0;
}

fn tm_u16(p: u64) -> u64 {
    return load8(p) | (load8(p + 1) << 8);
}

fn tm_u32(p: u64) -> u64 {
    return tm_u16(p) | (tm_u16(p + 2) << 16);
}

fn tm_le64(p: u64) -> u64 {
    return tm_u32(p) | (tm_u32(p + 4) << 32);
}

fn tm_be(p: u64, n: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < n fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

fn tm_page(pg: u64) -> u64 {
    if pg >= tm_np {
        exit(15);
    }
    return tm_b + tm_ps * pg;
}

// A read-only mapping of the NUL-terminated path p (its size in cv_fsz);
// exits 13 when it cannot be read.
fn tm_map(p: u64) -> u64 {
    let fd = syscall6(2, p, 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        exit(13);
    }
    syscall6(5, fd, cv_stat, 0, 0, 0, 0);
    let size = load64(cv_stat + 48);
    cv_fsz = size;
    let m = 0;
    if size > 0 {
        m = syscall6(9, 0, size, 1, 2, fd, 0);
        if slt(m, 0) == 1 {
            exit(13);
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return m;
}

// The key table's entry of hash h32 (an empty one when absent).
fn tk_find(h32: u64) -> u64 {
    let m = tk_cap - 1;
    let i = load64(h32) & m;
    while 1 fuel 1099511627776 {
        if load8(tk_fl + i) == 0 {
            return i;
        }
        if st_eq(tk_tab + 64 * i, h32, 32) == 1 {
            return i;
        }
        i = (i + 1) & m;
    }
    return 0;
}

fn tk_add(h32: u64) -> u64 {
    let i = tk_find(h32);
    if load8(tk_fl + i) == 0 {
        if 4 * (tk_n + 1) > 3 * tk_cap {
            exit(15);
        }
        st_cp32(tk_tab + 64 * i, h32);
        store8(tk_fl + i, 1);
        tk_n = tk_n + 1;
    }
    return 0;
}

// The preimage of h32; exits 14 when none (as cvp_get).
fn tk_get(h32: u64) -> u64 {
    let i = tk_find(h32);
    if load8(tk_fl + i) != 2 {
        flush();
        cv_word(13);
        sn_root(h32);
        put('\n');
        flush();
        exit(14);
    }
    return tk_tab + 64 * i + 32;
}

// A leaf node's value: its address (its size in cv_osz); a large value
// lives on overflow pages.
fn tm_val(nd: u64) -> u64 {
    let ks = tm_u16(nd + 6);
    let d = nd + 8 + ks;
    cv_osz = tm_u32(nd);
    if (load8(nd + 4) & 1) == 1 {
        let pg = tm_u32(d);
        let p = tm_page(pg);
        if (tm_u16(p + 10) & 4) == 0 || tm_ps * (tm_np - pg) < cv_osz + 20 {
            exit(15);
        }
        return p + 20;
    }
    return d;
}

// One value of tm_mode's table (key k, 32 bytes; value v, n bytes).
fn tm_item(k: u64, v: u64, n: u64) -> u64 {
    let pb = tm_hk + 64;
    let pc = tm_hk + 128;
    if tm_mode == 1 {
        tk_add(k);
        tm_na = tm_na + 1;
    } else if tm_mode == 3 {
        // reth's Account: 2 flag bytes (nonce length 4 bits, balance
        // length 6, code hash present 1), nonce, balance, code hash
        if n < 2 {
            exit(15);
        }
        let f = tm_u16(v);
        let nl = f & 15;
        let bl = (f >> 4) & 63;
        let hc = (f >> 10) & 1;
        // then, with reth's account-ext (T14+), u16 (big-endian) 33 and the
        // extension: TIP-1108's config commitment, tag 0x00 and its hash
        let base = 2 + nl + bl + 32 * hc;
        if nl > 8 || bl > 32 || (base != n && base + 35 != n) {
            exit(15);
        }
        let nonce = tm_be(v + 2, nl);
        st_zero32(pb);
        rlp_copy(pb + 32 - bl, v + 2 + nl, bl);
        if hc == 1 {
            st_cp32(pc, v + 2 + nl + bl);
        } else {
            st_cp32(pc, st_kempty);
        }
        let e = st_load_acct(tk_get(k), k, nonce, pb, pc);
        if e == 0 {
            exit(8);
        }
        cv_na = cv_na + 1;
        if base != n {
            if tm_be(v + base, 2) != 33 || load8(v + base + 2) != 0 {
                exit(15);
            }
            st_load_cc(e, v + base + 3);
            tm_ncc = tm_ncc + 1;
        }
    } else if tm_mode == 5 {
        // reth's Bytecode: u32 length, bytes, kind (2: analyzed, then
        // the original length; 4: EIP-7702)
        if n < 5 {
            exit(15);
        }
        let l = tm_be(v, 4);
        if 5 + l > n {
            exit(15);
        }
        let id = load8(v + 4 + l);
        let cl = l;
        if id == 2 {
            if 13 + l > n {
                exit(15);
            }
            cl = tm_be(v + 5 + l, 8);
            if cl > l {
                exit(15);
            }
        } else if id != 4 {
            exit(15);
        }
        if cl > 16777216 {
            exit(8);
        }
        rlp_copy(tm_code, v + 4, cl);
        st_keccak256(tm_code, cl, pc);
        let d = st_load_code(pc, cl);
        if d == 0 {
            exit(8);
        }
        rlp_copy(d, tm_code, cl);
    }
    return 0;
}

// One storage entry (a DUPSORT value: hashed slot 32 | compact value).
fn tm_dup(v: u64, n: u64) -> u64 {
    if n < 32 || n > 64 {
        exit(15);
    }
    if tm_mode == 2 {
        tk_add(v);
        tm_ns = tm_ns + 1;
    } else {
        let pc = tm_hk + 128;
        st_zero32(pc);
        rlp_copy(pc + 64 - n, v + 32, n - 32);
        cv_slot(tm_cur, tk_get(v), v, pc);
    }
    return 0;
}

// The main tree's node of a table (name k, ks bytes; d its tree record).
fn tm_name(k: u64, ks: u64, d: u64) -> u64 {
    let t = 0;
    while t < 3 fuel 3 {
        let i = 0;
        let w = t + 10;
        while w > 0 fuel 112 {
            if tm_w[i] == ' ' {
                w = w - 1;
            }
            i = i + 1;
        }
        let j = 0;
        while j < ks && tm_w[i + j] == load8(k + j) fuel 64 {
            j = j + 1;
        }
        if j == ks && tm_w[i + j] == ' ' {
            rlp_copy(tm_tr + 64 * t, d, 48);
            store64(tm_tr + 64 * t + 56, 1);
        }
        t = t + 1;
    }
    return 0;
}

// Every value under page p, in key order; dup: p is a duplicates tree or
// sub-page (its keys are the values).
fn tm_walk(p: u64, dup: u64, depth: u64) -> u64 {
    if depth > 64 {
        exit(15);
    }
    let fl = tm_u16(p + 10) & 0x67;
    let nk = tm_u16(p + 12) >> 1;
    let i = 0;
    if (fl & 0x20) != 0 {
        // DUPFIX: fixed-size values packed after the header
        let ks = tm_u16(p + 8);
        if dup == 0 {
            exit(15);
        }
        while i < nk fuel 1099511627776 {
            tm_dup(p + 20 + ks * i, ks);
            i = i + 1;
        }
        return 0;
    }
    while i < nk fuel 1099511627776 {
        let nd = p + 20 + tm_u16(p + 20 + 2 * i);
        if (fl & 1) != 0 {
            tm_walk(tm_page(tm_u32(nd)), dup, depth + 1);
        } else if (fl & 2) == 0 {
            exit(15);
        } else if dup == 1 {
            tm_dup(nd + 8, tm_u16(nd + 6));
        } else {
            let nf = load8(nd + 4);
            let ks = tm_u16(nd + 6);
            let k = nd + 8;
            let d = nd + 8 + ks;
            if tm_mode == 0 {
                if (nf & 2) == 2 && tm_u32(nd) == 48 {
                    tm_name(k, ks, d);
                }
            } else if ks != 32 {
                exit(15);
            } else if tm_mode == 2 || tm_mode == 4 {
                let c0 = cv_ns;
                if tm_mode == 4 {
                    tm_cur = cv_acct(tk_get(k));
                }
                if (nf & 6) == 6 {
                    let r = tm_u32(d + 8);
                    if r != 4294967295 {
                        tm_walk(tm_page(r), 1, depth + 1);
                    }
                } else if (nf & 4) == 4 {
                    tm_walk(d, 1, depth + 1);
                } else {
                    let v = tm_val(nd);
                    tm_dup(v, cv_osz);
                }
                // its slots, for st_compact_par's tasks
                if tm_mode == 4 && tm_nw > 1 && cv_ns > c0 {
                    st_load_count(tm_cur, cv_ns - c0);
                }
            } else {
                let v = tm_val(nd);
                tm_item(k, v, cv_osz);
            }
        }
        i = i + 1;
    }
    return 0;
}

fn tm_tree(t: u64, dup: u64) -> u64 {
    let r = tm_u32(tm_tr + 64 * t + 8);
    if r != 4294967295 {
        tm_walk(tm_page(r), dup, 0);
    }
    return 0;
}

fn tm_shared(n: u64) -> u64 {
    return syscall6(9, 0, n, 3, 16417, 18446744073709551615, 0);
}

// T <path> [workers]
fn tm_open() -> u64 {
    let t0 = fol_now_us();
    cv_get_path();
    tm_nw = get_dec();
    if tm_nw > TM_MAXW {
        tm_nw = TM_MAXW;
    }
    tm_b = tm_map(cv_path);
    let size = cv_fsz;
    if size < 3 * 4096 {
        exit(15);
    }
    // the page size is the free tree's dupfix_size in the first meta
    tm_ps = tm_u32(tm_b + 64);
    if tm_ps < 256 || tm_ps > 65536 || (tm_ps & (tm_ps - 1)) != 0 {
        exit(15);
    }
    tm_np = size / tm_ps;
    // the newest of the three meta pages whose two txnids agree
    let best = 3;
    let bt = 0;
    let m = 0;
    while m < 3 fuel 3 {
        let p = tm_b + tm_ps * m;
        let a = tm_le64(p + 28);
        if (tm_u16(p + 10) & 8) == 8 && a == tm_le64(p + 196) && (best == 3 || a > bt) {
            best = m;
            bt = a;
        }
        m = m + 1;
    }
    if best == 3 {
        exit(15);
    }
    tm_tr = mmap(256);
    tm_hk = mmap(256);
    tm_code = mmap(16777216);
    // the main tree (its record at 108 in the meta) names the tables
    tm_mode = 0;
    let r = tm_u32(tm_b + tm_ps * best + 116);
    if r != 4294967295 {
        tm_walk(tm_page(r), 0, 0);
    }
    if load64(tm_tr + 56) == 0 || load64(tm_tr + 120) == 0 || load64(tm_tr + 184) == 0 {
        exit(15);
    }
    tk_cap = st_pow2(2 * (tm_le64(tm_tr + 32) + tm_le64(tm_tr + 96) + 1));
    tk_tab = tm_shared(64 * tk_cap);
    tk_fl = tm_shared(tk_cap);
    tm_mode = 1;
    tm_tree(0, 0);
    tm_mode = 2;
    tm_tree(1, 0);
    tm_on = 1;
    tm_word(0);
    tm_kv(1, tm_na);
    tm_kv(2, tm_ns);
    tm_kv(3, tm_le64(tm_tr + 160));
    tm_kv(4, tk_n);
    tm_kv(5, fol_now_us() - t0);
    put('\n');
    flush();
    return 0;
}

// X / Z after T: the file and its offsets mapped and checked, for tm_load.
fn tm_file(slot: u64) -> u64 {
    if tm_nf >= TM_MAXF {
        exit(13);
    }
    let n = cv_get_path();
    let b = tm_map(cv_path);
    let dsz = cv_fsz;
    store8(cv_path + n, '.');
    store8(cv_path + n + 1, 'o');
    store8(cv_path + n + 2, 'f');
    store8(cv_path + n + 3, 'f');
    store8(cv_path + n + 4, 0);
    let ob = tm_map(cv_path);
    let osz = cv_fsz;
    let w = 8;
    if osz > 0 {
        w = load8(ob);
    }
    if w == 0 || w > 8 || (osz > 0 && (osz - 1) % w != 0) {
        exit(13);
    }
    let no = 0;
    if osz > 0 {
        no = (osz - 1) / w;
    }
    let need = 20 + 32 * slot;
    cv_ob = ob;
    let i = 0;
    while i + 1 < no fuel 1099511627776 {
        let a = cv_off(w, i);
        let e = cv_off(w, i + 1);
        if e < a + need || e > dsz {
            exit(13);
        }
        i = i + 1;
    }
    let f = tm_nf;
    tm_fb[f] = b;
    tm_fo[f] = ob;
    tm_fw[f] = w;
    tm_fr[f] = i;
    tm_fs[f] = slot;
    tm_nf = f + 1;
    cv_nrows = cv_nrows + i;
    cv_nfiles = cv_nfiles + 1;
    return 0;
}

// Rows lo .. hi of all the files (counted across them, in order): hashed
// in batches, each held key's preimage written.
fn tm_rows(lo: u64, hi: u64) -> u64 {
    let src = mmap(56 * TM_B);
    let len = src + 8 * TM_B;
    let dst = src + 16 * TM_B;
    let hs = src + 24 * TM_B;
    let base = 0;
    let f = 0;
    while f < tm_nf fuel 4096 {
        let r0 = tm_fr[f];
        let i = lo;
        if i < base {
            i = base;
        }
        let e = hi;
        if e > base + r0 {
            e = base + r0;
        }
        cv_ob = tm_fo[f];
        let w = tm_fw[f];
        let s = tm_fs[f];
        let fb = tm_fb[f] + 20 * s;
        let n = 20 + 12 * s;
        let last = 0;
        while i < e fuel 1099511627776 {
            let m = 0;
            while m < TM_B && i < e fuel 1099511627776 {
                let p = fb + cv_off(w, i - base);
                // a slot written in many blocks in a row is hashed once
                if s == 0 || last == 0 || st_eq(last, p, 32) == 0 {
                    store64(src + 8 * m, p);
                    store64(len + 8 * m, n);
                    store64(dst + 8 * m, hs + 32 * m);
                    m = m + 1;
                }
                last = p;
                i = i + 1;
            }
            keccak256_many(m, src, len, dst);
            let j = 0;
            while j < m fuel 256 {
                let k = tk_find(hs + 32 * j);
                if load8(tk_fl + k) == 1 {
                    rlp_copy(tk_tab + 64 * k + 32, load64(src + 8 * j), n);
                    store8(tk_fl + k, 2);
                }
                j = j + 1;
            }
        }
        base = base + r0;
        f = f + 1;
    }
    return 0;
}

// At W after T: the preimages (tm_nw workers), then every account, slot
// and code into the slabs in table order.
fn tm_load() -> u64 {
    let t0 = fol_now_us();
    flush();
    let rows = cv_nrows;
    let nw = tm_nw;
    if nw < 2 {
        tm_rows(0, rows);
    } else {
        let w = 0;
        while w < nw fuel TM_MAXW {
            let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
            if pid == 0 {
                tm_rows(rows * w / nw, rows * (w + 1) / nw);
                syscall6(231, 0, 0, 0, 0, 0, 0);
            }
            if slt(pid, 0) == 1 {
                exit(13);
            }
            tm_pid[w] = pid;
            w = w + 1;
        }
        let st = tm_hk + 192;
        w = 0;
        while w < nw fuel TM_MAXW {
            store64(st, 0);
            while syscall6(61, tm_pid[w], st, 0, 0, 0, 0) == wsub(0, 4) fuel 1048576 {
            }
            if (load64(st) & 65535) != 0 {
                exit(13);
            }
            w = w + 1;
        }
    }
    let found = 0;
    let i = 0;
    while i < tk_cap fuel 1099511627776 {
        if load8(tk_fl + i) == 2 {
            found = found + 1;
        }
        i = i + 1;
    }
    cv_word(9);
    tm_kv(7, tm_nf);
    tm_kv(8, rows);
    tm_kv(9, found);
    tm_kv(5, fol_now_us() - t0);
    put('\n');
    flush();
    tm_mode = 3;
    tm_tree(0, 0);
    tm_mode = 4;
    tm_tree(1, 0);
    tm_mode = 5;
    tm_tree(2, 0);
    // every preimage is in the state now: free the key table (shared
    // anonymous, about 65 bytes a key: 130 GiB for moderato's 917M keys)
    // before W rebuilds the tries
    syscall6(11, tk_tab, 64 * tk_cap, 0, 0, 0, 0);
    syscall6(11, tk_fl, tk_cap, 0, 0, 0, 0);
    tk_tab = 0;
    tk_fl = 0;
    tm_on = 2;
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
                let rawlen = get_hex(raw, RAW_CAP);
                pn = 1;
                codec_err = 0;
                let e = dec_field(DEC_DEP, K_STRUCT, S_BLOCK, 0, raw, rawlen);
                if e != 0 || rd_end != raw + rawlen {
                    exit(10);
                }
                imp_seal(0);
                imp_advance(0);
                have_r = 1;
            } else if tag == 'A' {
                get_hex(pa, 64);
                let nonce = get_dec();
                cv_hex32(pb);
                cv_hex32(pc);
                st_keccak256(pa, 20, hk);
                cv_account(pa, hk, nonce, pb, pc);
            } else if tag == 'S' {
                get_hex(pa, 64);
                cv_hex32(pb);
                cv_hex32(pc);
                st_keccak256(pb, 32, hk);
                cv_slot(cv_acct(pa), pb, hk, pc);
            } else if tag == 'a' {
                get_hex(pa, 64);
                cv_hex32(pb);
                let nonce = get_dec();
                let cl = get_hex(code, 16777216);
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
            } else if tag == 'T' {
                tm_open();
            } else if tag == 'X' {
                if tm_on == 1 {
                    tm_file(0);
                } else {
                    cv_changesets(0, hk);
                }
            } else if tag == 'Z' {
                if tm_on == 1 {
                    tm_file(1);
                } else {
                    cv_changesets(1, hk);
                }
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
                let cl = get_hex(code, 16777216);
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
                if tm_on == 1 {
                    tm_load();
                }
                snap_get_path(0);
                sf_gen = 0;
                // workers rebuild the storage tries (no output buffered
                // across their fork)
                flush();
                if tm_nw > 1 {
                    st_par_w = tm_nw;
                }
                st_load_done(imp_p_number);
                st_par_w = 0;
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
