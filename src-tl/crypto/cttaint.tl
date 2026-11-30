// cttaint: constant time by default. Secret values flow from the sources a
// program declares to every function they reach, whatever its name, and
// every such function must keep its timing independent of them. ctx86
// (crypto/ctx86.tl) runs this pass on the tokens tl0c lexed for a whole
// program, then checks the machine code of the functions it finds.
//
// Sources (comment lines, declared once where the secret lives):
//   // ct-secret: a b   before a fn: the bytes its pointer parameters a, b
//                       point to are secret (a key, a nonce, a plaintext)
//   // ct-secret: return before a fn: what it returns points to secret
//                       memory (the accessor of a secret's mapping)
//   // ct-secret        before a var: its contents are secret; before a
//                       const: it is the offset of a secret field, so an
//                       address computed from it points into secret memory
//
// Model. Every value carries two sets of sources: S (it may be secret) and
// P (it may point into secret memory). A source is bit 63 (always: a
// declared source or a secret global) or a parameter of the function the
// value is in: bit 2k (parameter k is secret) or bit 2k + 1 (it points
// into secret memory). Function summaries say which sources make the
// return value S or P, which make the memory a pointer parameter points to
// receive a secret (a store of an S value through it), and which make a
// global receive one, so a helper that copies or loads whatever it is given
// (mem_ld8, a byte copy) is secret only where its caller passes a secret.
// Reads: g[i] of a secret global and load64/load8 through a P address are
// S. Writes: an S value stored into a global, through store64/store8 or
// vcopy into memory, or through a callee's parameter makes that memory
// secret: a global array's contents, the field const the address names (a
// struct in arena memory: only that field turns secret) or, through a
// parameter, the caller's argument, the same way. Locals are flow-
// insensitive (every assignment joins); everything is a least fixed point,
// so it holds for every input. A function handles a secret when any of its
// values is S or P in some caller's context (bits of its parameters that
// some call site passes S or P, joined over all call sites).
//
// Rules on every function that handles a secret (cttaint: FN FILE:LINE:):
//   branch   no if, while, && or || on an S value (an early return is a
//            branch)
//   loop     loop conditions and fuel are not S
//   index    every a[e] has e not S (no secret-dependent addresses)
//   div      / and % have no S operand (division time depends on data)
//   addr     load64/load8/store64/store8/prefetch addresses and the
//            vcopy/vzero/veq/viszero addresses and lengths are not S
//   call     no call2 (generated code) with an S or P argument and no
//            syscall with an S argument
//   pubarg   an argument in a callee's "// ct-public: ..." position is not
//            S (ctlint's contract: the callee's loop bounds and addresses
//            depend on it)
//   pubfn    no caller passes an S or P argument to a ct-public-fn function
// Escapes, each counted in the summary line:
//   // ct-declassify: why   before a let, an assignment or a return: the
//                           value is published on purpose (a tag check's
//                           verdict, a public key); before a call: what it
//                           writes is (a record's plaintext the protocol
//                           treats as public); before an if: its condition
//                           is (a tag or confirmation check's verdict)
// An if on a secret whose then block only halts (exit, or a call of a
// function that never returns, with no else) is a guard, not a branch:
// like tl0's own checks it is never taken while the program runs.
//   // ct-trusted: why      before a statement: its rules are not checked
//                           (a call into the SHA-NI or ChaCha JIT); before
//                           a fn: none of its statements' rules are
//   // ct-public-out: a b   before a fn: what it writes through a, b is
//                           published (a signature, a public key, a
//                           ciphertext and its tag), so callers' memory
//                           it writes stays public
//   // ct-reset: G ..: why  before a fn: every call of it begins a new
//                           instance of the scratch globals G (or
//                           overwrites in full what parameter G points
//                           to): a declared kill (see "scratch state")
//   // ct-public            before a var or a const (also "// ct-public:
//                           why"): public metadata (a
//                           length, a counter, a flag) even inside secret
//                           state: reads of it and loads through an address
//                           naming it are public, secret stores into it are
//                           published
//   // ct-public-fn: why    before a fn: it runs on public data only (a
//                           signature check, decoding a public point) but
//                           reads scratch globals signing also writes, which
//                           a flow-insensitive pass sees as secret. With
//                           every function called only from such functions
//                           (the public region), its rules are not checked
//                           and its calls pass no secret to shared callees;
//                           pubfn above still holds for it
// tl0's checked + - * and bounds checks compile to never-taken branches to
// the trap, so they do not make timing depend on data while none fires.
//
// Diagnostics: ctx86 LIST -v lists the functions that handle a secret, the
// memory that holds one and the scratch globals; ctx86 LIST -v FN G adds
// FN's scratch views, and for global G its kills, the functions that read
// it before a kill and a chain from every root that opens it.

const CT_C = 9223372036854775808;
const CT_NP = 31;
const CT_NP2 = 32;
const CT_REC = 256;
const CT_EFN = 2097152;
const CT_CL = 262144;
const CT_LT = 65536;
const CT_NA = 65536;
const CT_GB = 64;
const CT_ROUNDS = 400;
// A field offset is below 2^24 (larger consts are masks and sentinels).
const CT_FIELD_MAX = 16777216;
const CT_K_S = 0;
const CT_K_P = 1;
// line kinds
const CT_LN_CODE = 0;
const CT_LN_BLANK = 1;
const CT_LN_COM = 2;
const CT_LN_ATTR = 3;
const CT_LN_DECL = 4;
const CT_LN_TRUST = 5;
const CT_LN_PUB = 6;
const CT_LN_SEC = 7;
const CT_LN_PFN = 8;
const CT_LN_POUT = 9;
const CT_LN_PUBG = 10;
// rules
const CT_R_BRANCH = 0;
const CT_R_LOOP = 1;
const CT_R_INDEX = 2;
const CT_R_DIV = 3;
const CT_R_ADDR = 4;
const CT_R_CALL = 5;
const CT_R_PUBARG = 6;
const CT_R_PUBFN = 7;

// Per symbol: a global's contents are secret; a scalar global's value or a
// const points into secret memory.
var tt_gs: [u8; SYM_CAP];
var tt_gp: [u8; SYM_CAP];
// Per symbol: "// ct-public" before a var or const: it holds public
// metadata (a length, a counter, a flag) even inside secret state. Reads of
// it are public, an address naming it is public memory, and secret stores
// into it are published (counted in the summary as public fields).
var tt_gpub: [u8; SYM_CAP];
// Per symbol: a const declared with @slots (a slot name, never a scale).
var tt_slotc: [u8; SYM_CAP];
var tt_w_slots: [u8; 32] = "slots";
var tt_ngpub: u64;
// Per symbol: the function (index + 1) whose store first made it secret
// (0: declared), for ctx86 -v.
var tt_gwhy: [u64; SYM_CAP];
var tt_gwt: [u64; SYM_CAP];
var tt_curt: u64;
// Per function index: the return value's S and P sources, the context
// (sources its callers make true, bit 63 always set), its ct-public
// parameter mask, its ct-secret parameter mask, whether it handles a secret
// and its violations.
var tt_rs: [u64; MAX_FN];
var tt_rp: [u64; MAX_FN];
// Per function index: up to four field consts its return value's address
// is computed from (ns_at(c, NS_TR) returns c + NS_TR), so a store through
// what it returns marks that field, not all of c.
var tt_rk: [u64; 262144];
var tt_cx: [u64; MAX_FN];
var tt_pubm: [u64; MAX_FN];
var tt_secm: [u64; MAX_FN];
// Per function index: "// ct-secret: return": what it returns points
// into secret memory (an accessor of a secret's mapping).
var tt_secr: [u8; MAX_FN];
var tt_tnt: [u8; MAX_FN];
// Per function index: 1 when its body has no if, else, break, continue,
// && or || (ctx86 holds such a function to the strict jump rule).
var tt_brf: [u8; MAX_FN];
var tt_fv: [u64; MAX_FN];
// Per function index and parameter position: the sources that make the
// memory the parameter points to receive a secret.
var tt_ef: [u64; CT_EFN];
// Conditional marks of globals and field consts: per function a chain of
// (symbol, kind, sources).
var tt_clh: [u64; MAX_FN];
var cl_s: [u64; CT_CL];
var cl_k: [u64; CT_CL];
var cl_t: [u64; CT_CL];
var cl_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_ncl: u64;
// Marks of a function's locals (a pointer local whose memory receives a
// secret, so later loads through it are S): per function a chain of
// (local symbol, sources).
// Array effects: an S value stored into array g at an index computed from
// parameters (a slot and offsets), per function a chain of (the mask of
// those parameters, g, sources). A caller
// passing a field or slot const there makes that const secret (only those
// elements); one passing nothing it can name (a literal) makes g secret.
var tt_aeh: [u64; MAX_FN];
var ae_k: [u64; CT_CL];
var ae_g: [u64; CT_CL];
var ae_t: [u64; CT_CL];
var ae_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_nae: u64;
// Function-private globals: a global array or var only one function
// uses, and never by address (tl0 has no local arrays: its scratch), is a
// local of that function: its secrecy follows that function's inputs, not
// every caller's. Per symbol: the function index + 1 (0: shared or not
// yet seen, MAX_FN + 1: used by more than one or by address); per function
// a chain of them.
var tt_priv: [u64; SYM_CAP];
var tt_pgh: [u64; MAX_FN];
var pg_s: [u64; CT_CL];
var pg_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_npg: u64;
var tt_npriv: u64;
var tt_lmh: [u64; MAX_FN];
var lm_s: [u64; CT_CL];
var lm_t: [u64; CT_CL];
var lm_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_nlm: u64;
// The function being walked: its locals (1) and parameters (2) with their
// S and P sets and positions.
var tt_isl: [u8; SYM_CAP];
var tt_ls: [u64; SYM_CAP];
var tt_lp: [u64; SYM_CAP];
var tt_pk: [u64; SYM_CAP];
var tt_vis: [u8; SYM_CAP];
var tt_lt: [u64; CT_LT];
@capacity(CT_LT, fatal) var tt_nlt: u64;
var tt_cur: u64;
var tt_b0: u64;
var tt_b1: u64;
var tt_chg: u64;
var tt_sig: u64;
// ev's result
var ev_s: u64;
var ev_p: u64;
// A call's argument sets and token ranges (tt_args).
var tt_as: [u64; CT_NP2];
var tt_ap: [u64; CT_NP2];
var tt_aa: [u64; CT_NP2];
var tt_ab: [u64; CT_NP2];
var tt_na: u64;
// tt_mark_addr's gathered bases
var tt_bg: [u64; CT_GB];
var tt_bk: [u64; CT_GB];
var tt_nb: u64;
// Line kinds and the annotation lines' text.
var tt_lnk: [u8; MAX_SRC];
var an_line: [u64; CT_NA];
var an_off: [u64; CT_NA];
var an_end: [u64; CT_NA];
@capacity(CT_NA, fatal) var tt_nan: u64;
// counts
var tt_ntnt: u64;
var tt_nct: u64;
var tt_nok: u64;
var tt_nv: u64;
var tt_ndecl: u64;
var tt_ntrust: u64;
var tt_nsrc: u64;
var tt_nround: u64;
var tt_trust_end: u64;
var tt_trust_cnt: u64;
var tt_cond_end: u64;
// The file table ctx86 fills: per file its path in tt_paths and its first
// line.
var tt_fpath: [u64; MAX_FILES];
var tt_fplen: [u64; MAX_FILES];
var tt_fline: [u64; MAX_FILES];
var tt_paths: [u8; 1048576];
@capacity(1048576, fatal) var tt_npaths: u64;
@capacity(MAX_FILES, fatal) var tt_nfiles: u64;

// Per function index: 0 when its file is a test harness (under tests/ or
// crypto/drivers/: known-answer checks compare secret outputs on purpose),
// where secrets flow through but no rule is checked.
var tt_insc: [u8; MAX_FN];
var tt_nharn: u64;
// Per function index: 1 with a "// ct-public-fn: why" line (it runs on
// public data only: signature verification, decoding a public point, that
// shares scratch globals with signing). Its rules are not checked, but no
// caller may pass it a secret (rule pubfn), so the escape covers only what
// it reads from shared scratch.
var tt_pfn: [u8; MAX_FN];
// Per function index: its "// ct-public-out: a b" parameters (what it
// writes through them is published: a signature, a public key, a
// ciphertext), whose memory its secret stores do not mark for callers.
var tt_poutm: [u64; MAX_FN];
var tt_nguard: u64;
var tt_npfn: u64;
// The public region: ct-public-fn functions and every function called only
// from the region (tt_pub); tt_npc: a function has a caller outside it.
var tt_pub: [u8; MAX_FN];
var tt_npc: [u8; MAX_FN];
var tt_called: [u8; MAX_FN];
var tt_npub: u64;
var tt_w_tests: [u8; 32] = "tests/";
var tt_w_drv: [u8; 32] = "crypto/drivers/";

var tt_m_rule: [u8; 64] = "branch loop index div addr call pubarg pubfn ";
var tt_m_head: [u8; 16] = "cttaint: ";
var tt_tgt: u64;

// x + 1 saturating (a count).
@total fn tt_inc(x: u64) -> u64 {
    if x == 0xffffffffffffffff {
        return x;
    }
    return x + 1;
}

@total fn tt_isp(t: u64, p: u64) -> u64 {
    return sf_isp(t, p);
}

@total fn tt_id(t: u64) -> u64 {
    return sf_tk(t) == TK_IDENT;
}

// The bit of parameter k's S (p 0) or P (p 1) source; 0 past CT_NP.
@total fn tt_bit(k: u64, p: u64) -> u64 {
    if k >= CT_NP || p > 1 {
        return 0;
    }
    return 1 << (2 * k + p);
}

@total fn tt_efi(i: u64, k: u64) -> u64 {
    if i >= MAX_FN || k >= CT_NP2 {
        fail_at(1, 0);
    }
    let x = i * 32 + k;
    if x >= CT_EFN {
        fail_at(1, 0);
    }
    return x;
}

// ---- the file table (ctx86 adds each file as it reads it) ----

// File j starts at line l; its path is cx_path[off..off + n].
fn tt_add_file(l: u64, off: u64, n: u64) -> u64 {
    let j = tt_nfiles;
    if j >= MAX_FILES || n > 500 || off > 7 {
        fail_at(1, 0);
    }
    tt_fline[j] = l;
    let p = tt_npaths;
    tt_fpath[j] = p;
    let k = 0;
    while k < n fuel 512 {
        if p >= 1048576 {
            fail_at(1, 0);
        }
        tt_paths[p] = cx_path[k + off];
        p = p + 1;
        k = k + 1;
    }
    tt_fplen[j] = n;
    tt_npaths = p;
    tt_nfiles = j + 1;
    return 0;
}

// The path of file f starts with the n bytes of w.
@span(w, 32)
fn tt_path_is(f: u64, w: u64, n: u64) -> u64 {
    if f >= tt_nfiles || f >= MAX_FILES || n > 32 {
        return 0;
    }
    if tt_fplen[f] < n {
        return 0;
    }
    let a = tt_fpath[f];
    let k = 0;
    while k < n fuel 32 {
        let x = wadd(a, k);
        if x >= 1048576 {
            return 0;
        }
        if tt_paths[x] != load8(w + k) {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Is function i's file checked (not a test harness)?
fn tt_scope(i: u64) -> u64 {
    let f = sf_file_of(sf_ft(i));
    return !tt_path_is(f, bufaddr(tt_w_tests), 6) && !tt_path_is(f, bufaddr(tt_w_drv), 15);
}

// "path:line" of token t: the list entry its line falls in (an entry may
// itself hold several files, as the validator's program does).
fn tt_put_where(t: u64) -> u64 {
    let l = sf_tl(t);
    let f = 0;
    let j = 0;
    while j < tt_nfiles && j < MAX_FILES fuel MAX_FILES {
        if tt_fline[j] <= l {
            f = j;
        }
        j = j + 1;
    }
    if f >= tt_nfiles || f >= MAX_FILES {
        put_num(l);
        return 0;
    }
    let a = tt_fpath[f];
    let n = tt_fplen[f];
    let k = 0;
    while k < n && k < 512 fuel 512 {
        let x = wadd(a, k);
        if x >= 1048576 {
            fail_at(1, 0);
        }
        put(tt_paths[x]);
        k = k + 1;
    }
    put(':');
    let s = tt_fline[f];
    if l >= s {
        put_num(wadd(l - s, 1));
    } else {
        put_num(l);
    }
    return 0;
}

// ---- line kinds and annotations ----

// src[i..] starts with the n bytes of w.
@span(w, 32)
fn tt_at(i: u64, w: u64, n: u64) -> u64 {
    if n > 32 {
        return 0;
    }
    let k = 0;
    while k < n fuel 32 {
        let j = wadd(i, k);
        if j >= len || j >= MAX_SRC {
            return 0;
        }
        if src[j] != load8(w + k) {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

var tt_w_decl: [u8; 32] = "// ct-declassify";
var tt_w_trust: [u8; 32] = "// ct-trusted:";
var tt_w_pub: [u8; 32] = "// ct-public:";
var tt_w_sec: [u8; 32] = "// ct-secret";
var tt_w_pfn: [u8; 32] = "// ct-public-fn:";
var tt_w_pout: [u8; 32] = "// ct-public-out:";
var tt_w_pubg: [u8; 32] = "// ct-public";
var tt_w_reset: [u8; 32] = "// ct-reset:";

// Classify every line of src (the lexer's numbering: the first line is 1,
// a file separator does not end a line).
fn tt_lines() -> u64 {
    let i = 0;
    let line = 1;
    let st = 0;
    while i < len && i < MAX_SRC && st < MAX_SRC fuel MAX_SRC {
        st = st + 1;
        // skip blanks and file separators at the line's start
        while i < len && i < MAX_SRC && (src[i] == ' ' || src[i] == '\t' || src[i] == 28 || src[i] == '\r') fuel MAX_SRC {
            i = i + 1;
        }
        let k = CT_LN_CODE;
        let a = i;
        if i >= len || i >= MAX_SRC {
            k = CT_LN_BLANK;
        } else if src[i] == '\n' {
            k = CT_LN_BLANK;
        } else if src[i] == '@' {
            k = CT_LN_ATTR;
        } else if tt_at(i, bufaddr(tt_w_decl), 16) {
            k = CT_LN_DECL;
        } else if tt_at(i, bufaddr(tt_w_trust), 14) {
            k = CT_LN_TRUST;
        } else if tt_at(i, bufaddr(tt_w_reset), 12) {
            k = CT_LN_RESET;
            a = i + 12;
        } else if tt_at(i, bufaddr(tt_w_pfn), 16) {
            k = CT_LN_PFN;
        } else if tt_at(i, bufaddr(tt_w_pout), 17) {
            k = CT_LN_POUT;
            a = i + 17;
        } else if tt_at(i, bufaddr(tt_w_pub), 13) {
            k = CT_LN_PUB;
            a = i + 13;
        } else if tt_at(i, bufaddr(tt_w_pubg), 12) && (i + 12 >= len || i + 12 >= MAX_SRC || src[i + 12] == '\n' || src[i + 12] == ' ') {
            k = CT_LN_PUBG;
        } else if tt_at(i, bufaddr(tt_w_sec), 12) {
            k = CT_LN_SEC;
            a = i + 12;
        } else if src[i] == '/' && tt_at(i, bufaddr(tt_w_sec), 2) {
            k = CT_LN_COM;
        }
        while i < len && i < MAX_SRC && src[i] != '\n' fuel MAX_SRC {
            i = i + 1;
        }
        if line < MAX_SRC {
            tt_lnk[line] = k;
        }
        if k == CT_LN_PUB || k == CT_LN_SEC || k == CT_LN_POUT || k == CT_LN_RESET {
            let n = tt_nan;
            if n >= CT_NA {
                fail_at(1, 0);
            }
            an_line[n] = line;
            an_off[n] = a;
            an_end[n] = i;
            tt_nan = n + 1;
        }
        i = i + 1;
        line = wadd(line, 1);
    }
    return 0;
}

@total fn tt_lk(l: u64) -> u64 {
    if l >= MAX_SRC {
        return CT_LN_CODE;
    }
    return tt_lnk[l];
}

// The annotation of kind k among the comment and attribute lines right
// above line l (at most 24), as its an_ index + 1, or 0.
fn tt_ann_above(l: u64, k: u64) -> u64 {
    let x = l;
    let n = 0;
    while n < 24 && x > 1 fuel 24 {
        x = x - 1;
        let lk = tt_lk(x);
        if lk == k {
            let j = 0;
            while j < tt_nan && j < CT_NA fuel CT_NA {
                if an_line[j] == x {
                    return j + 1;
                }
                j = j + 1;
            }
            return 0;
        }
        if lk == CT_LN_CODE {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}

@total fn is_word_byte(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

// Does annotation a (an an_ index + 1) name symbol s (a word of its text)?
fn tt_names(a: u64, s: u64) -> u64 {
    if a == 0 || a > CT_NA || s >= SYM_CAP {
        return 0;
    }
    let p = an_off[a - 1];
    let e = an_end[a - 1];
    let st = sym_start[s];
    let sl = sym_len[s];
    if e > len || e > MAX_SRC || st >= POOL_CAP || sl > POOL_CAP - st || sl == 0 {
        return 0;
    }
    let sn = 0;
    while p < e && sn < MAX_SRC fuel MAX_SRC {
        sn = sn + 1;
        while p < e && !is_word_byte(src[p]) fuel MAX_SRC {
            p = p + 1;
        }
        let w = p;
        while p < e && is_word_byte(src[p]) fuel MAX_SRC {
            p = p + 1;
        }
        if p >= w && p - w == sl {
            let k = 0;
            let ok = 1;
            while k < sl fuel POOL_CAP {
                let x = st + k;
                let y = w + k;
                if x >= POOL_CAP || y >= MAX_SRC {
                    fail_at(1, 0);
                }
                if sym_pool[x] != src[y] {
                    ok = 0;
                }
                k = k + 1;
            }
            if ok {
                return 1;
            }
        }
        if p == w {
            return 0;
        }
    }
    return 0;
}

// The statement at token t has the annotation line kind k among the
// comment lines right above it (an annotation may run on over more).
fn tt_stmt_ann(t: u64, k: u64) -> u64 {
    let x = sf_tl(t);
    let n = 0;
    while n < 8 && x > 1 fuel 8 {
        x = x - 1;
        let lk = tt_lk(x);
        if lk == k {
            return 1;
        }
        if lk != CT_LN_COM && lk != CT_LN_DECL && lk != CT_LN_TRUST && lk != CT_LN_BLANK {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}

// The var or const at line l has an annotation line of kind k right above
// it (through other comment, attribute and blank lines: a build that blanks
// comment lines keeps the annotations).
fn tt_decl_ann(l: u64, k: u64) -> u64 {
    let x = l;
    let n = 0;
    while n < 8 && x > 1 fuel 8 {
        x = x - 1;
        let lk = tt_lk(x);
        if lk == k {
            return 1;
        }
        if lk != CT_LN_COM && lk != CT_LN_BLANK && lk != CT_LN_ATTR {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}

// Function i has a "// ct-public-fn: why" line among the comment and
// attribute lines above it.
fn tt_fn_ann(i: u64, k: u64) -> u64 {
    let ft = sf_ft(i);
    if ft < 2 {
        return 0;
    }
    let x = sf_tl(ft - 2);
    let n = 0;
    while n < 24 && x > 1 fuel 24 {
        x = x - 1;
        let lk = tt_lk(x);
        if lk == k {
            return 1;
        }
        if lk == CT_LN_CODE {
            return 0;
        }
        n = n + 1;
    }
    return 0;
}

// ---- symbols ----

// Does symbol s spell the n bytes of w?
@span(w, 32)
fn tt_sym_is(s: u64, w: u64, n: u64) -> u64 {
    if s >= SYM_CAP || n > 32 {
        return 0;
    }
    let a = sym_start[s];
    if sym_len[s] != n || a >= POOL_CAP - 32 {
        return 0;
    }
    let k = 0;
    while k < n fuel 32 {
        if sym_pool[a + k] != load8(w + k) {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

// Is the const declared at token t (its "const") preceded on its line by
// an @slots attribute?
fn tt_has_slots(t: u64) -> u64 {
    let l = sf_tl(t);
    let u = t;
    let n = 0;
    while u >= 2 && n < 64 fuel 64 {
        u = u - 1;
        if sf_tl(u) != l {
            return 0;
        }
        if tt_isp(u - 1, P_AT) && tt_id(u) && tt_sym_is(sf_ts(u), bufaddr(tt_w_slots), 5) {
            return 1;
        }
        n = n + 1;
    }
    return 0;
}

// Is token t a scale (an operand of *, /, << or >>), not a name?
fn tt_scale(t: u64) -> u64 {
    if t < 1 || t >= MAX_TOK - 1 {
        return 0;
    }
    return tt_isp(t - 1, P_STAR) || tt_isp(t - 1, P_SLASH) || tt_isp(t - 1, P_SHL) || tt_isp(t - 1, P_SHR) || tt_isp(t + 1, P_STAR) || tt_isp(t + 1, P_SLASH) || tt_isp(t + 1, P_SHL) || tt_isp(t + 1, P_SHR);
}

@total fn tt_is_fn(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    return fn_def[s] != 0 && sf_fi[s] != 0;
}

@total fn tt_is_gv(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    return gv_def[s] != 0;
}

@total fn tt_is_arr(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    if gv_def[s] == 0 {
        return 0;
    }
    let ty = gv_ty[s];
    if ty >= MAX_TY {
        return 0;
    }
    return ty_kind[ty] == TYK_ARR || ty_kind[ty] == TYK_ARRN;
}

@total fn tt_is_cn(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    return cn_def[s] != 0;
}

@total fn tt_local(s: u64) -> u64 {
    if s >= SYM_CAP {
        return 0;
    }
    return tt_isl[s];
}

// ---- the function being walked ----

fn tt_note_local(s: u64, k: u64) -> u64 {
    if s >= SYM_CAP {
        fail_at(1, 0);
    }
    if tt_isl[s] == 0 {
        let n = tt_nlt;
        if n >= CT_LT {
            fail_at(1, 0);
        }
        tt_lt[n] = s;
        tt_nlt = n + 1;
    }
    tt_isl[s] = k;
    return 0;
}

// Set up function i: its parameters and locals; its body in tt_b0..tt_b1
// (the tokens between its braces).
fn tt_begin(i: u64) -> u64 {
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        tt_isl[s] = 0;
        tt_ls[s] = 0;
        tt_lp[s] = 0;
        tt_vis[s] = 0;
        k = k + 1;
    }
    tt_nlt = 0;
    k = 0;
    while k < tt_nshl && k < CT_SG fuel CT_SG {
        let q = sg_shl[k];
        if q < CT_SG {
            sg_sha[q] = 0;
        }
        k = k + 1;
    }
    tt_nshl = 0;
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    tt_cur = i;
    let lp = sf_ft(i);
    if lp >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let rp = sf_match(lp);
    let t = lp + 1;
    let pk = 0;
    let sm = tt_secm[i];
    while t < rp && t < MAX_TOK - 1 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_COLON) {
            let s = sf_ts(t);
            tt_note_local(s, 2);
            tt_pk[s] = pk;
            tt_ls[s] = tt_bit(pk, 0);
            tt_lp[s] = tt_bit(pk, 1);
            if pk < CT_NP && ((sm >> pk) & 1) == 1 {
                tt_lp[s] = tt_lp[s] | CT_C;
            }
            if pk < CT_NP {
                // memory this function writes a secret into through it
                tt_lp[s] = tt_lp[s] | tt_ef[tt_efi(i, pk)];
            }
            pk = wadd(pk, 1);
        }
        t = t + 1;
    }
    let lb = t0_find_lb(rp);
    let e = sf_match(lb);
    if lb >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    tt_b0 = lb + 1;
    tt_b1 = e;
    t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 1 fuel MAX_TOK {
        if sf_iskw(t, S_LET) && tt_id(t + 1) {
            tt_note_local(sf_ts(t + 1), 1);
        }
        t = t + 1;
    }
    // the scratch globals (function-private ones among them)
    if tt_nosg == 0 && tt_nsg != 0 {
        tt_sg_begin(i, pk);
    }
    let c = tt_lmh[i];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        let ls = lm_s[c - 1];
        if ls >= SYM_CAP {
            fail_at(1, 0);
        }
        if tt_isl[ls] != 0 {
            tt_lp[ls] = tt_lp[ls] | lm_t[c - 1];
        }
        c = lm_nx[c - 1];
        n = n + 1;
    }
    return 0;
}

// Local s of the current function points to memory that receives a secret
// under m: later loads through it are S.
fn tt_mark_local(s: u64, m: u64) -> u64 {
    if m == 0 || s >= SYM_CAP {
        return 0;
    }
    let f = tt_cur;
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let c = tt_lmh[f];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        if lm_s[c - 1] == s {
            if (lm_t[c - 1] | m) != lm_t[c - 1] {
                lm_t[c - 1] = lm_t[c - 1] | m;
                tt_chg = 1;
            }
            return 0;
        }
        c = lm_nx[c - 1];
        n = n + 1;
    }
    let j = tt_nlm;
    if j >= CT_CL {
        fail_at(1, 0);
    }
    lm_s[j] = s;
    lm_t[j] = m;
    lm_nx[j] = tt_lmh[f];
    tt_lmh[f] = j + 1;
    tt_nlm = j + 1;
    tt_chg = 1;
    return 0;
}

// The end of the statement at t: its ';' at depth 0, or the '{' that opens
// a block (an if or while), or b.
fn tt_stmt_end(t: u64, b: u64) -> u64 {
    let i = t;
    let st = 0;
    while i < b && i < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(i, P_SEMI) || tt_isp(i, P_LB) {
            return i;
        }
        if tt_isp(i, P_LP) || tt_isp(i, P_LS) {
            i = wadd(sf_match(i), 1);
        } else {
            i = i + 1;
        }
    }
    return b;
}

// Token t starts a statement: the body's first token or after ; { }.
fn tt_stmt_start(t: u64) -> u64 {
    if t <= tt_b0 {
        return 1;
    }
    return tt_isp(t - 1, P_SEMI) || tt_isp(t - 1, P_LB) || tt_isp(t - 1, P_RB);
}

// ---- expressions ----

// The end of the argument starting at x in a call whose ')' is c: its ','
// at depth 0, or c.
fn tt_arg_end(x: u64, c: u64) -> u64 {
    let i = x;
    let st = 0;
    while i < c && i < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(i, P_COMMA) {
            return i;
        }
        if tt_isp(i, P_LP) || tt_isp(i, P_LS) {
            i = wadd(sf_match(i), 1);
        } else {
            i = i + 1;
        }
    }
    return c;
}

// Is s an intrinsic whose result carries nothing of its arguments?
@total fn tt_opaque(s: u64) -> u64 {
    return s == S_STORE64 || s == S_STORE8 || s == S_VCOPY || s == S_VZERO || s == S_PREFETCH || s == S_CALL2 || s == S_SYSCALL6 || s == S_READ || s == S_WRITE || s == S_EXIT || s == S_ARENA || s == S_MMAP || s == S_ARGC || s == S_ARGV || s == S_MPROTECT || s == S_ARENA_RESERVE || s == S_CALLDEPTH;
}

// The S and P sets of tokens a..b into ev_s and ev_p.
fn ev(a: u64, b: u64) -> u64 {
    return ev_d(CT_REC, a, b);
}

@rec(CT_REC) fn ev_d(dep: u64, a: u64, b: u64) -> u64 {
    let rs = 0;
    let rp = 0;
    if dep == 0 {
        ev_s = CT_C;
        ev_p = 0;
        return 0;
    }
    let t = a;
    let st = 0;
    while t < b && t < MAX_TOK - 3 && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(t, P_DOT) {
            // a field name: not a variable
            t = t + 2;
        } else if tt_id(t) {
            let s = sf_ts(t);
            if tt_isl[s] == 4 && tt_is_arr(s) && !tt_isp(t + 1, P_LS) {
                // a scratch array by name: its address
                rp = rp | tt_ls[s] | tt_lp[s];
                t = t + 1;
            } else if tt_local(s) != 0 {
                rs = rs | tt_ls[s];
                rp = rp | tt_lp[s];
                t = t + 1;
            } else if tt_isp(t + 1, P_LP) {
                let c = sf_match(t + 1);
                if s == S_LOAD64 || s == S_LOAD8 || s == S_VEQ || s == S_VISZERO {
                    ev_d(dep - 1, t + 2, c);
                    if tt_names_pub(t + 2, c) {
                        rs = rs | ev_s;
                    } else {
                        rs = rs | ev_s | ev_p;
                    }
                } else if s == S_BUFADDR {
                    if tt_id(t + 2) {
                        let g = sf_ts(t + 2);
                        if tt_gs[g] != 0 {
                            rp = rp | CT_C;
                        }
                        if tt_isl[g] == 4 {
                            rp = rp | tt_ls[g] | tt_lp[g];
                        }
                    }
                } else if tt_opaque(s) {
                    rs = rs | 0;
                } else if tt_is_fn(s) {
                    let g = sf_fn_of(s);
                    let gs = tt_rs[g];
                    let gp = tt_rp[g];
                    if (gs & CT_C) != 0 {
                        rs = rs | CT_C;
                    }
                    if (gp & CT_C) != 0 {
                        rp = rp | CT_C;
                    }
                    let x = t + 2;
                    let k = 0;
                    let sa = 0;
                    while x < c && x < MAX_TOK && sa < MAX_TOK fuel MAX_TOK {
                        sa = sa + 1;
                        let y = tt_arg_end(x, c);
                        ev_d(dep - 1, x, y);
                        let as = ev_s;
                        let ap = ev_p;
                        if k < CT_NP {
                            if ((gs >> (2 * k)) & 1) == 1 {
                                rs = rs | as;
                            }
                            if ((gs >> (2 * k + 1)) & 1) == 1 {
                                rs = rs | ap;
                            }
                            if ((gp >> (2 * k)) & 1) == 1 {
                                rp = rp | as;
                            }
                            if ((gp >> (2 * k + 1)) & 1) == 1 {
                                rp = rp | ap;
                            }
                            k = k + 1;
                        }
                        x = wadd(y, 1);
                    }
                    // the scratch state it opens
                    tt_ev_vargs(g, gs, gp);
                    rs = rs | ev_vs;
                    rp = rp | ev_vp;
                } else {
                    // an intrinsic of values (wadd .. bswap): its arguments
                    ev_d(dep - 1, t + 2, c);
                    rs = rs | ev_s;
                    rp = rp | ev_p;
                }
                t = wadd(c, 1);
            } else if tt_isp(t + 1, P_LS) {
                let c = sf_match(t + 1);
                if tt_gs[s] != 0 && tt_gpub[s] == 0 {
                    rs = rs | CT_C;
                }
                ev_d(dep - 1, t + 2, c);
                // a secret index, or one into a secret slot
                rs = rs | ev_s;
                if tt_gpub[s] == 0 {
                    rs = rs | ev_p;
                }
                t = wadd(c, 1);
            } else {
                if tt_gpub[s] != 0 {
                    rs = rs | 0;
                } else if tt_is_gv(s) {
                    if tt_is_arr(s) {
                        if tt_gs[s] != 0 {
                            rp = rp | CT_C;
                        }
                    } else {
                        if tt_gs[s] != 0 {
                            rs = rs | CT_C;
                        }
                        if tt_gp[s] != 0 {
                            rp = rp | CT_C;
                        }
                    }
                } else if tt_is_cn(s) && tt_gp[s] != 0 {
                    rp = rp | CT_C;
                }
                t = t + 1;
            }
        } else {
            t = t + 1;
        }
    }
    ev_s = rs;
    ev_p = rp;
    return 0;
}

// Do tokens a..b name a ct-public const or global outside brackets (an
// address of a public field)?
fn tt_names_pub(a: u64, b: u64) -> u64 {
    let t = a;
    let n = 0;
    while t < b && t < MAX_TOK && n < MAX_TOK fuel MAX_TOK {
        n = n + 1;
        if tt_isp(t, P_LP) || tt_isp(t, P_LS) {
            t = wadd(sf_match(t), 1);
        } else {
            if tt_id(t) && tt_gpub[sf_ts(t)] != 0 {
                return 1;
            }
            t = t + 1;
        }
    }
    return 0;
}

// The arguments of the call whose '(' is at lp into tt_aa/tt_ab and their
// sets into tt_as/tt_ap; tt_na of them (at most CT_NP2).
fn tt_args(lp: u64) -> u64 {
    let c = sf_match(lp);
    let x = wadd(lp, 1);
    let k = 0;
    let st = 0;
    while x < c && x < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        let y = tt_arg_end(x, c);
        if k < CT_NP2 {
            ev(x, y);
            tt_as[k] = ev_s;
            tt_ap[k] = ev_p;
            tt_aa[k] = x;
            tt_ab[k] = y;
            tt_vg[k] = 0;
            k = k + 1;
        }
        x = wadd(y, 1);
    }
    tt_na = k;
    return c;
}

// Source set m of the callee, in the caller's terms (tt_args').
fn tt_subst(m: u64) -> u64 {
    let r = m & CT_C;
    let k = 0;
    while k < tt_na && k < CT_NP fuel CT_NP2 {
        if ((m >> (2 * k)) & 1) == 1 {
            r = r | tt_as[k];
        }
        if ((m >> (2 * k + 1)) & 1) == 1 {
            r = r | tt_ap[k];
        }
        k = k + 1;
    }
    return r;
}

// ---- the local fixed point ----

// The first token of the right-hand side if t starts "let x = e" or
// "x = e" (or x.f = e), and its target symbol in tt_tgt; else 0.
fn tt_asg(t: u64) -> u64 {
    if t >= MAX_TOK - 4 {
        return 0;
    }
    if sf_iskw(t, S_LET) && tt_id(t + 1) {
        tt_tgt = sf_ts(t + 1);
        let r = t + 2;
        let n = 0;
        while n < 64 && r < tt_b1 && r < MAX_TOK && !tt_isp(r, P_EQ) && !tt_isp(r, P_SEMI) fuel 64 {
            r = r + 1;
            n = n + 1;
        }
        if r < MAX_TOK - 1 && tt_isp(r, P_EQ) {
            return r + 1;
        }
        return 0;
    }
    if tt_id(t) && tt_stmt_start(t) {
        let s = sf_ts(t);
        if tt_isp(t + 1, P_EQ) {
            tt_tgt = s;
            return t + 2;
        }
        if tt_isp(t + 1, P_DOT) && tt_id(t + 2) && tt_isp(t + 3, P_EQ) {
            tt_tgt = s;
            return t + 4;
        }
        if tt_isp(t + 1, P_LS) && tt_local(s) != 0 {
            // a function-private global's element
            let c = sf_match(t + 1);
            if c < MAX_TOK - 2 && tt_isp(c + 1, P_EQ) {
                tt_tgt = s;
                return c + 2;
            }
        }
    }
    return 0;
}

// Join every assignment into its local until nothing changes.
fn tt_locals() -> u64 {
    let changed = 1;
    let r = 0;
    while changed && r < 4096 fuel 4096 {
        changed = 0;
        r = r + 1;
        let t = tt_b0;
        while t < tt_b1 && t < MAX_TOK fuel MAX_TOK {
            let x = tt_asg(t);
            if x != 0 {
                let s = tt_tgt;
                if tt_local(s) != 0 {
                    let e = tt_stmt_end(x, tt_b1);
                    let vs = 0;
                    let vp = 0;
                    if !tt_stmt_ann(t, CT_LN_DECL) {
                        ev(x, e);
                        vs = ev_s;
                        vp = ev_p;
                    }
                    if (tt_ls[s] | vs) != tt_ls[s] || (tt_lp[s] | vp) != tt_lp[s] {
                        tt_ls[s] = tt_ls[s] | vs;
                        tt_lp[s] = tt_lp[s] | vp;
                        changed = 1;
                    }
                }
            }
            t = t + 1;
        }
    }
    return 0;
}

// ---- marks ----

// Mark symbol g (kind CT_K_S: its contents; CT_K_P: what it points to) as
// receiving a secret under the current function's sources m.
fn tt_mark(g: u64, k: u64, m: u64) -> u64 {
    if m == 0 || g >= SYM_CAP {
        return 0;
    }
    if tt_isl[g] == 4 {
        // a scratch global: the current function's view
        return tt_sg_mark(g, k, m);
    }
    if tt_gpub[g] != 0 {
        return 0;
    }
    if (m & CT_C) != 0 {
        if k == CT_K_S {
            if tt_gs[g] == 0 {
                tt_gs[g] = 1;
                tt_gwt[g] = tt_curt;
                tt_gwhy[g] = wadd(tt_cur, 1);
                tt_chg = 1;
            }
        } else if tt_gp[g] == 0 {
            tt_gp[g] = 1;
            tt_gwt[g] = tt_curt;
            tt_gwhy[g] = wadd(tt_cur, 1);
            tt_chg = 1;
        }
        return 0;
    }
    let f = tt_cur;
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let c = tt_clh[f];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        if cl_s[c - 1] == g && cl_k[c - 1] == k {
            if (cl_t[c - 1] | m) != cl_t[c - 1] {
                cl_t[c - 1] = cl_t[c - 1] | m;
                tt_chg = 1;
            }
            return 0;
        }
        c = cl_nx[c - 1];
        n = n + 1;
    }
    let j = tt_ncl;
    if j >= CT_CL {
        fail_at(1, 0);
    }
    cl_s[j] = g;
    cl_k[j] = k;
    cl_t[j] = m;
    cl_nx[j] = tt_clh[f];
    tt_clh[f] = j + 1;
    tt_ncl = j + 1;
    tt_chg = 1;
    return 0;
}

fn tt_addb(s: u64, k: u64) -> u64 {
    let i = 0;
    while i < tt_nb && i < CT_GB fuel CT_GB {
        if tt_bg[i] == s && tt_bk[i] == k {
            return 0;
        }
        i = i + 1;
    }
    let n = tt_nb;
    if n >= CT_GB {
        return 0;
    }
    tt_bg[n] = s;
    tt_bk[n] = k;
    tt_nb = n + 1;
    return 0;
}

// Gather the bases of the address tokens a..b: globals (kind 0), field
// consts (kind 1), parameters (kind 2) and locals (kind 3), through locals'
// assignments and calls whose return derives from a parameter.
fn tt_gather(a: u64, b: u64) -> u64 {
    return tt_gather_d(16, a, b);
}

@rec(16) fn tt_gather_d(dep: u64, a: u64, b: u64) -> u64 {
    if dep == 0 {
        return 0;
    }
    let t = a;
    let st = 0;
    while t < b && t < MAX_TOK - 3 && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(t, P_DOT) {
            t = t + 2;
        } else if tt_isp(t, P_MINUS) && tt_id(t + 1) && !tt_isp(t + 2, P_LP) && !tt_isp(t + 2, P_LS) {
            // what is subtracted is an offset (p - base), not a base
            t = t + 2;
        } else if tt_id(t) {
            let s = sf_ts(t);
            let lk = tt_local(s);
            if lk == 2 {
                tt_addb(s, 2);
                t = t + 1;
            } else if lk == 1 {
                tt_addb(s, 3);
                if tt_vis[s] == 0 {
                    tt_vis[s] = 1;
                    // every assignment to s
                    let u = tt_b0;
                    while u < tt_b1 && u < MAX_TOK fuel MAX_TOK {
                        let x = tt_asg(u);
                        if x != 0 && tt_tgt == s {
                            tt_gather_d(dep - 1, x, tt_stmt_end(x, tt_b1));
                        }
                        u = u + 1;
                    }
                }
                t = t + 1;
            } else if tt_isp(t + 1, P_LP) {
                let c = sf_match(t + 1);
                if s == S_BUFADDR && tt_id(t + 2) {
                    tt_addb(sf_ts(t + 2), 0);
                } else if tt_is_fn(s) {
                    let g = sf_fn_of(s);
                    let gp = tt_rp[g];
                    let q = 0;
                    while q < 4 fuel 4 {
                        let kc = tt_rk[g * 4 + q];
                        if kc != 0 {
                            tt_addb(kc, 1);
                        }
                        q = q + 1;
                    }
                    let x = t + 2;
                    let k = 0;
                    let sa = 0;
                    while x < c && x < MAX_TOK && sa < MAX_TOK fuel MAX_TOK {
                        sa = sa + 1;
                        let y = tt_arg_end(x, c);
                        if k < CT_NP {
                            if ((gp >> (2 * k + 1)) & 1) == 1 {
                                tt_gather_d(dep - 1, x, y);
                            }
                            k = k + 1;
                        }
                        x = wadd(y, 1);
                    }
                } else if s == S_WADD || s == S_WSUB {
                    tt_gather_d(dep - 1, t + 2, c);
                }
                t = wadd(c, 1);
            } else if tt_isp(t + 1, P_LS) {
                // a[i]'s value is not an address of a
                t = wadd(sf_match(t + 1), 1);
            } else {
                if tt_is_gv(s) {
                    tt_addb(s, 0);
                } else if tt_is_cn(s) && (tt_slotc[s] != 0 || (!tt_scale(t) && cn_val[s] < CT_FIELD_MAX)) {
                    // a field or slot name (a scale like a limb count, or
                    // a mask like U64_ALL, is not one)
                    tt_addb(s, 1);
                }
                t = t + 1;
            }
        } else {
            t = t + 1;
        }
    }
    return 0;
}

// Array effect: g at an index from parameter k of the current function
// receives a secret under m.
fn tt_mark_ae(k: u64, g: u64, m: u64) -> u64 {
    if m == 0 {
        return 0;
    }
    if tt_dbgg != 0 && tt_dbgg == g + 1 {
        cx_puts(tt_m_ae, 32);
        cx_put_sym(sf_fs(tt_cur));
        put(' ');
        put_num(k);
        put(' ');
        tt_put_where(tt_curt);
        put('\n');
    }
    let f = tt_cur;
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let c = tt_aeh[f];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        if ae_k[c - 1] == k && ae_g[c - 1] == g {
            if (ae_t[c - 1] | m) != ae_t[c - 1] {
                ae_t[c - 1] = ae_t[c - 1] | m;
                tt_chg = 1;
            }
            return 0;
        }
        c = ae_nx[c - 1];
        n = n + 1;
    }
    let j = tt_nae;
    if j >= CT_CL {
        fail_at(1, 0);
    }
    ae_k[j] = k;
    ae_g[j] = g;
    ae_t[j] = m;
    ae_nx[j] = tt_aeh[f];
    tt_aeh[f] = j + 1;
    tt_nae = j + 1;
    tt_chg = 1;
    return 0;
}

// Array g at the index tokens a..b receives a secret under m: the slot
// consts (@slots) the index names turn secret, or through a parameter the
// caller's argument does; with neither, all of g.
fn tt_mark_index(g: u64, a: u64, b: u64, m: u64) -> u64 {
    if m == 0 || g >= SYM_CAP || tt_gpub[g] != 0 {
        return 0;
    }
    if tt_isl[g] == 4 {
        return tt_sg_mark(g, CT_K_S, m);
    }
    tt_nb = 0;
    tt_gather(a, b);
    return tt_mark_bases(g, m);
}

// Array g at an index with the bases tt_mark_index or a call's array
// effect gathered (tt_bg) receives a secret under m: the slot consts among
// them turn secret, or through parameters (all of one store's, as one
// effect) the caller's arguments do; with neither, all of g.
fn tt_mark_bases(g: u64, m: u64) -> u64 {
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        tt_vis[s] = 0;
        k = k + 1;
    }
    let named = 0;
    let pm = 0;
    let i = 0;
    while i < tt_nb && i < CT_GB fuel CT_GB {
        let s = tt_bg[i];
        let bk = tt_bk[i];
        if bk == 1 && s < SYM_CAP && tt_slotc[s] != 0 {
            // a slot name (@slots): only its elements
            tt_mark(s, CT_K_P, m);
            named = 1;
        } else if bk == 2 && s < SYM_CAP {
            let pk = tt_pk[s];
            if pk < CT_NP {
                pm = pm | (1 << pk);
            }
        }
        i = i + 1;
    }
    if pm != 0 && named == 0 {
        // one effect for the store's parameters together: a caller that
        // names a slot for any of them names where it stores (an index
        // that names a slot itself stays in it: its parameters are
        // offsets)
        tt_mark_ae(pm, g, m);
        named = 1;
    }
    if named == 0 {
        if tt_dbgg != 0 && tt_dbgg == g + 1 {
            cx_puts(tt_m_whole, 32);
            cx_put_sym(sf_fs(tt_cur));
            put(' ');
            tt_put_where(tt_curt);
            put(' ');
            put_num(m);
            put('\n');
        }
        tt_mark(g, CT_K_S, m);
    }
    return 0;
}

var tt_m_whole: [u8; 32] = "cttaint whole array: ";
var tt_m_ae: [u8; 32] = "cttaint array effect: ";

// The memory the address tokens a..b point to receives a secret under m.
fn tt_mark_addr(a: u64, b: u64, m: u64) -> u64 {
    if m == 0 {
        return 0;
    }
    tt_nb = 0;
    tt_gather(a, b);
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        tt_vis[s] = 0;
        k = k + 1;
    }
    let hg = 0;
    let hc = 0;
    let i = 0;
    while i < tt_nb && i < CT_GB fuel CT_GB {
        if tt_bk[i] == 0 {
            hg = 1;
        } else if tt_bk[i] == 1 {
            hc = 1;
        }
        if tt_bk[i] <= 1 && tt_bg[i] < SYM_CAP && tt_gpub[tt_bg[i]] != 0 {
            // a store into a public field: published
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < tt_nb && i < CT_GB fuel CT_GB {
        let s = tt_bg[i];
        let bk = tt_bk[i];
        if bk == 0 {
            if tt_is_arr(s) {
                tt_mark(s, CT_K_S, m);
            } else {
                tt_mark(s, CT_K_P, m);
            }
        } else if bk == 1 && hg == 0 {
            tt_mark(s, CT_K_P, m);
        } else if bk == 3 {
            tt_mark_local(s, m);
        } else if bk == 2 && hg == 0 && hc == 0 {
            if s >= SYM_CAP {
                fail_at(1, 0);
            }
            let pk = tt_pk[s];
            if pk < CT_NP && ((tt_poutm[tt_cur] >> pk) & 1) == 0 {
                let x = tt_efi(tt_cur, pk);
                if (tt_ef[x] | m) != tt_ef[x] {
                    tt_ef[x] = tt_ef[x] | m;
                    tt_chg = 1;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// ---- summaries ----

// Add the field consts among the bases of return expression a..b to
// function i's tt_rk.
fn tt_ret_consts(i: u64, a: u64, b: u64) -> u64 {
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    tt_nb = 0;
    tt_gather(a, b);
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        tt_vis[s] = 0;
        k = k + 1;
    }
    let j = 0;
    while j < tt_nb && j < CT_GB fuel CT_GB {
        if tt_bk[j] == 1 {
            let c = tt_bg[j];
            let q = 0;
            let have = 0;
            while q < 4 fuel 4 {
                if tt_rk[i * 4 + q] == c {
                    have = 1;
                }
                q = q + 1;
            }
            q = 0;
            while q < 4 && have == 0 fuel 4 {
                if tt_rk[i * 4 + q] == 0 {
                    tt_rk[i * 4 + q] = c;
                    have = 1;
                    tt_chg = 1;
                }
                q = q + 1;
            }
        }
        j = j + 1;
    }
    return 0;
}

// The effects of the call of function symbol s whose '(' is at lp.
fn tt_call_eff(s: u64, lp: u64) -> u64 {
    let g = sf_fn_of(s);
    tt_args(lp);
    tt_vargs(g);
    // tt_mark_addr evaluates nothing (tt_gather reads tokens), so tt_as,
    // tt_ap and tt_aa stay this call's
    let na = tt_na;
    let k = 0;
    while k < na && k < CT_NP fuel CT_NP {
        let m = tt_subst(tt_ef[tt_efi(g, k)]);
        if m != 0 {
            tt_mark_addr(tt_aa[k], tt_ab[k], m);
        }
        k = k + 1;
    }
    let c = tt_clh[g];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        let m = tt_subst(cl_t[c - 1]);
        if m != 0 {
            tt_mark(cl_s[c - 1], cl_k[c - 1], m);
        }
        c = cl_nx[c - 1];
        n = n + 1;
    }
    c = tt_aeh[g];
    n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        let m = tt_subst(ae_t[c - 1]);
        let pm = ae_k[c - 1];
        let g2 = ae_g[c - 1];
        if m != 0 && g2 < SYM_CAP && tt_gpub[g2] == 0 {
            if tt_isl[g2] == 4 {
                tt_sg_mark(g2, CT_K_S, m);
            } else {
                // the bases of every argument the store's index came from
                tt_nb = 0;
                let k = 0;
                while k < na && k < CT_NP fuel CT_NP {
                    if ((pm >> k) & 1) == 1 {
                        tt_gather(tt_aa[k], tt_ab[k]);
                    }
                    k = k + 1;
                }
                tt_mark_bases(g2, m);
            }
        }
        c = ae_nx[c - 1];
        n = n + 1;
    }
    tt_sg_calleff(g);
    return 0;
}

// Function i's summary from its body under the current ones (none in the
// public region: what it computes and stores is public).
fn tt_sum(i: u64) -> u64 {
    if i >= MAX_FN || tt_pub[i] != 0 || tt_insc[i] == 0 {
        // (nor in a test harness: its vectors are public)
        return 0;
    }
    tt_begin(i);
    tt_locals();
    let rs = 0;
    let rp = 0;
    let t = tt_b0;
    // the end of a statement whose effects are published (ct-declassify)
    let de = 0;
    while t < tt_b1 && t < MAX_TOK - 3 fuel MAX_TOK {
        tt_curt = t;
        if tt_stmt_start(t) && tt_stmt_ann(t, CT_LN_DECL) {
            de = tt_stmt_end(t, tt_b1);
        }
        if t < de {
            rs = rs | 0;
        } else if sf_iskw(t, S_RETURN) {
            let e = tt_stmt_end(t + 1, tt_b1);
            if !tt_stmt_ann(t, CT_LN_DECL) {
                ev(t + 1, e);
                rs = rs | ev_s;
                rp = rp | ev_p;
            }
            tt_ret_consts(i, t + 1, e);
        } else if tt_id(t) && tt_isp(t + 1, P_LP) {
            let s = sf_ts(t);
            if tt_local(s) != 0 {
                rs = rs | 0;
            } else if s == S_STORE64 || s == S_STORE8 {
                tt_args(t + 1);
                if tt_na == 2 {
                    tt_mark_addr(tt_aa[0], tt_ab[0], tt_as[1]);
                }
            } else if s == S_VCOPY {
                tt_args(t + 1);
                if tt_na == 3 {
                    tt_mark_addr(tt_aa[0], tt_ab[0], tt_ap[1] | tt_as[1]);
                }
            } else if tt_is_fn(s) {
                tt_call_eff(s, t + 1);
            }
        }
        // a store into a global: g = e, g[i] = e, g.f = e
        if t >= de && tt_id(t) && tt_stmt_start(t) && tt_local(sf_ts(t)) == 0 && tt_is_gv(sf_ts(t)) {
            let g = sf_ts(t);
            let x = t + 1;
            let ia = 0;
            let ib = 0;
            if tt_isp(x, P_LS) {
                ia = x + 1;
                ib = sf_match(x);
                x = wadd(ib, 1);
            } else if tt_isp(x, P_DOT) {
                x = x + 2;
            }
            if x < MAX_TOK - 1 && tt_isp(x, P_EQ) {
                let e = tt_stmt_end(x + 1, tt_b1);
                ev(x + 1, e);
                let vs = ev_s;
                let vp = ev_p;
                if ia != 0 {
                    tt_mark_index(g, ia, ib, vs);
                } else {
                    tt_mark(g, CT_K_S, vs);
                }
                if !tt_is_arr(g) {
                    tt_mark(g, CT_K_P, vp);
                }
            }
        }
        t = t + 1;
    }
    tt_sg_effects(i);
    if tt_secr[i] != 0 {
        rp = rp | CT_C;
    }
    if (tt_rs[i] | rs) != tt_rs[i] || (tt_rp[i] | rp) != tt_rp[i] {
        tt_rs[i] = tt_rs[i] | rs;
        tt_rp[i] = tt_rp[i] | rp;
        tt_chg = 1;
    }
    return 0;
}

// ---- contexts ----

// Join the sources function i's call sites make true into each callee's
// context; 1 when one grew.
fn tt_ctx(i: u64) -> u64 {
    if i >= MAX_FN || tt_pub[i] != 0 || tt_insc[i] == 0 {
        // the region runs on public data, a harness on test vectors: their
        // calls pass no secret
        return 0;
    }
    tt_begin(i);
    tt_locals();
    let sig = tt_cx[i];
    let grew = 0;
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 1 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_LP) {
            let s = sf_ts(t);
            if tt_local(s) == 0 && tt_is_fn(s) {
                let g = sf_fn_of(s);
                tt_args(t + 1);
                tt_vargs(g);
                let m = tt_cx[g];
                let k = 0;
                while k < tt_na && k < CT_NP fuel CT_NP {
                    if (tt_as[k] & sig) != 0 {
                        m = m | tt_bit(k, 0);
                    }
                    if (tt_ap[k] & sig) != 0 {
                        m = m | tt_bit(k, 1);
                    }
                    k = k + 1;
                }
                if m != tt_cx[g] {
                    tt_cx[g] = m;
                    grew = 1;
                }
            }
        }
        t = t + 1;
    }
    return grew;
}

// ---- function-private globals ----

fn tt_privs(n: u64) -> u64 {
    let i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        tt_begin(i);
        let t = tt_b0;
        while t < tt_b1 && t < MAX_TOK - 1 fuel MAX_TOK {
            if t >= 1 && tt_id(t) && !tt_isp(t - 1, P_DOT) {
                let s = sf_ts(t);
                if tt_is_gv(s) && tt_local(s) == 0 {
                    let byaddr = !tt_isp(t + 1, P_LS) && tt_is_arr(s);
                    if t >= 2 && sf_iskw(t - 2, S_BUFADDR) {
                        byaddr = 1;
                    }
                    let v = tt_priv[s];
                    if byaddr || tt_gs[s] != 0 || tt_gpub[s] != 0 {
                        tt_priv[s] = MAX_FN + 1;
                    } else if v == 0 {
                        tt_priv[s] = i + 1;
                    } else if v != i + 1 {
                        tt_priv[s] = MAX_FN + 1;
                    }
                }
            }
            t = t + 1;
        }
        i = i + 1;
    }
    let g = 0;
    while g < SYM_CAP fuel SYM_CAP {
        let v = tt_priv[g];
        if v != 0 && v <= MAX_FN && tt_is_arr(g) {
            let j = tt_npg;
            if j >= CT_CL {
                fail_at(1, 0);
            }
            pg_s[j] = g;
            pg_nx[j] = tt_pgh[v - 1];
            tt_pgh[v - 1] = j + 1;
            tt_npg = j + 1;
            tt_npriv = tt_inc(tt_npriv);
        }
        g = g + 1;
    }
    return 0;
}

// ---- the public region ----

// Note function i's callees: called, and called from outside the region
// when i is outside it.
fn tt_callees(i: u64) -> u64 {
    tt_begin(i);
    // (a test harness's calls count as outside: library functions only a
    // harness calls are still checked)
    let out = tt_pub[i] == 0;
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 1 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_LP) {
            let s = sf_ts(t);
            if tt_local(s) == 0 && tt_is_fn(s) {
                let g = sf_fn_of(s);
                tt_called[g] = 1;
                if out {
                    tt_npc[g] = 1;
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// The region: from the ct-public-fn functions, add every function that is
// called and only from the region (not a declared source), until none.
fn tt_region(n: u64) -> u64 {
    let grew = 1;
    let r = 0;
    while grew && r < CT_ROUNDS fuel CT_ROUNDS {
        grew = 0;
        r = r + 1;
        let i = 0;
        while i < n && i < MAX_FN fuel MAX_FN {
            tt_npc[i] = 0;
            tt_called[i] = 0;
            i = i + 1;
        }
        i = 0;
        while i < n && i < MAX_FN fuel MAX_FN {
            tt_callees(i);
            i = i + 1;
        }
        i = 0;
        while i < n && i < MAX_FN fuel MAX_FN {
            if tt_pub[i] == 0 && tt_called[i] != 0 && tt_npc[i] == 0 && tt_secm[i] == 0 {
                tt_pub[i] = 1;
                grew = 1;
            }
            i = i + 1;
        }
    }
    return 0;
}

// ---- scratch state: kills, opens and per-call-tree secrecy ----
//
// A global that some function provably overwrites in full (a scratch
// state: a hash's chaining value and block buffer, a field slot) does not
// carry one program-wide secrecy flag. Each function sees it as a local
// whose secrecy is the join of what it and its callees store into it, plus
// the state it had when the function was entered (its pseudo-parameter,
// bound at each call site to the caller's own view, like a parameter of
// the summary) when some read of it in the function is not preceded, on
// every path from the entry, by a kill. A kill is
//   K1  G = e;                          a scalar global (declared ones)
//   K2  G[c] = e; ...                   constant-index stores at one block
//                                       level covering every element
//   K3  i = 0; while i < N fuel F { ... G[i] = e; ... i = i + 1; }
//                                       N is G's length, i is assigned only
//                                       by the body's last statement, no
//                                       break, continue or return in it
//   K4  let p = bufaddr(G); store64(p + c, e); ...
//                                       constant-offset stores at one block
//                                       level covering every byte
//   K5  a call of a function that kills G on every path to its return
//   K6  "// ct-reset: G ...: why" above a fn: declared (an escape, counted):
//       every call of it begins a new instance of the state (sha256_init:
//       s2blk's bytes below s2_fill, 0 after it, are written after it).
// A kill in a nested block does not dominate past it. Kills and opens are
// least fixed points over the call graph: a function that reads the state
// its caller left (sha256_update, sha256_final) passes the read up to its
// caller, and on up to the first function that killed it before; where no
// function on the way kills it, the read reaches the common ancestor of
// every writer, whose view joins every store. So the state's secrecy is
// followed for every interleaving of calls, only no longer joined across
// the call trees a kill separates.
//
// What it assumes on top of the rest: a kill overwrites the whole global
// (proven for K1-K5, declared for K6); memory reached through a pointer
// loaded from memory is not followed (as everywhere in cttaint).

const CT_SG = 1024;
const CT_SGW = 16;
const CT_KD = 128;
const CT_KP = 64;
const CT_NONE = 18446744073709551615;
const CT_LN_RESET = 11;

var tt_sgid: [u64; SYM_CAP];
var sg_sym: [u64; CT_SG];
var tt_nsg: u64;
var tt_sgover: u64;
var tt_vover: u64;
// Per function and scratch global: killed on every path (tt_kl), opened
// (tt_op); CT_SGW words each.
var tt_kl: [u64; 1048576];
var tt_op: [u64; 1048576];
// Per function: its declared resets (K6), a kill at its entry too.
var tt_kd: [u64; 1048576];
// The walk's kills, its block stack, the kills at every return, the
// global a loop's block kills when it closes (K3) and the partial kills
// (K2 elements, K4 bytes) of each block level.
var tt_kk: [u64; CT_SGW];
var tt_kret: [u64; CT_SGW];
var tt_ks: [u64; 2048];
// Kills a loop makes when its block closes: (global, bits (0: all of
// it), the block's depth).
// An if's arms: per block depth, the block's kind (1: an if or else
// arm), whether its last statement returns, and per statement depth the
// kills every arm of the if chain so far makes (tt_kja) and whether a
// plain else closes it.
var kb_kind: [u8; CT_KD];
var kb_ret: [u8; CT_KD];
var tt_kja: [u64; 2048];
var kb_fin: [u8; CT_KD];
var tt_knk: u64;
var kq_g: [u64; CT_KP];
var kq_b: [u64; CT_KP];
var kq_d: [u64; CT_KP];
var tt_nkq: u64;
var kp_g: [u64; CT_KP];
var kp_u: [u64; CT_KP];
var kp_b: [u64; CT_KP];
var kp_d: [u64; CT_KP];
var tt_nkp: u64;
var tt_kdep: u64;
var tt_kmode: u64;
var tt_kchg: u64;
// Per let-local: 1 + G when its only assignment is bufaddr(G) (K4),
// CT_PAL_NO when it has another.
var tt_pal: [u64; SYM_CAP];
const CT_PAL_NO = 262144;
var tt_nkill: u64;
var tt_nreset: u64;
var tt_nosg: u64;
var tt_kround: u64;
var tt_oround: u64;
var tt_ndemote: u64;
// Per function index: its parameter count (its first pseudo-parameter's
// position).
var tt_npf: [u64; MAX_FN];
// Per function: the marks of its scratch locals (stores through an address
// and callees' effects), applied when it is walked; and its effects on
// them for callers (chains of (global, kind, sources)).
var tt_smh: [u64; MAX_FN];
var sm_g: [u64; CT_CL];
var sm_k: [u64; CT_CL];
var sm_t: [u64; CT_CL];
var sm_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_nsm: u64;
var tt_mmh: [u64; MAX_FN];
var mm_g: [u64; CT_CL];
var mm_k: [u64; CT_CL];
var mm_t: [u64; CT_CL];
var mm_nx: [u64; CT_CL];
@capacity(CT_CL, fatal) var tt_nmm: u64;
// A call's pseudo-arguments: 1 + the scratch global at position k.
var tt_vg: [u64; CT_NP2];
var ev_vs: u64;
var ev_vp: u64;
// A scratch global the current function shadows with a local or parameter
// of the same name: its view kept here, by scratch id.
var sg_sha: [u8; CT_SG];
var sg_shs: [u64; CT_SG];
var sg_shp: [u64; CT_SG];
var sg_shk: [u64; CT_SG];
var sg_shl: [u64; CT_SG];
@capacity(CT_SG, fatal) var tt_nshl: u64;

@total fn tt_sgw(i: u64, w: u64) -> u64 {
    if i >= MAX_FN || w >= CT_SGW {
        fail_at(1, 0);
    }
    return i * CT_SGW + w;
}

// The scratch id of global g, or CT_SG.
@total fn tt_sgq(g: u64) -> u64 {
    if g >= SYM_CAP {
        return CT_SG;
    }
    let v = tt_sgid[g];
    if v == 0 || v > CT_SG {
        return CT_SG;
    }
    return v - 1;
}

@total fn tt_bitq(q: u64) -> u64 {
    return 1 << (q & 63);
}

fn tt_sg_add(g: u64) -> u64 {
    if g >= SYM_CAP {
        return 0;
    }
    if tt_sgid[g] != 0 || gv_def[g] == 0 || tt_gs[g] != 0 || tt_gp[g] != 0 || tt_gpub[g] != 0 {
        return 0;
    }
    let n = tt_nsg;
    if n >= CT_SG {
        tt_sgover = tt_inc(tt_sgover);
        return 0;
    }
    sg_sym[n] = g;
    tt_sgid[g] = n + 1;
    tt_nsg = n + 1;
    return 0;
}

// A global array's length and its element size in bytes (0: not one).
fn tt_alen(g: u64) -> u64 {
    if g >= SYM_CAP || gv_def[g] == 0 {
        return 0;
    }
    let ty = gv_ty[g];
    if ty >= MAX_TY {
        return 0;
    }
    if ty_kind[ty] == TYK_ARR {
        return ty_b[ty];
    }
    if ty_kind[ty] == TYK_ARRN {
        let c = ty_b[ty];
        if c < SYM_CAP && cn_def[c] != 0 {
            return cn_val[c];
        }
    }
    return 0;
}

fn tt_aesz(g: u64) -> u64 {
    if g >= SYM_CAP || gv_def[g] == 0 {
        return 0;
    }
    let ty = gv_ty[g];
    if ty >= MAX_TY {
        return 0;
    }
    if ty_a[ty] == TY_U8 {
        return 1;
    }
    return 8;
}

// The value of a literal or const token, or CT_NONE.
fn tt_kconst(t: u64) -> u64 {
    if t >= MAX_TOK {
        return CT_NONE;
    }
    if sf_tk(t) == TK_NUM {
        return sf_tv(t);
    }
    if tt_id(t) {
        let s = sf_ts(t);
        if cn_def[s] != 0 && tt_isl[s] == 0 {
            return cn_val[s];
        }
    }
    return CT_NONE;
}

// n low bits set (n <= 64).
@total fn tt_ones(n: u64) -> u64 {
    if n >= 64 {
        return 18446744073709551615;
    }
    return (1 << n) - 1;
}

@total fn tt_khas(q: u64) -> u64 {
    if q >= CT_SG {
        return 0;
    }
    return ((tt_kk[q >> 6] >> (q & 63)) & 1) == 1;
}

// The walk kills global g here.
fn tt_kill(g: u64) -> u64 {
    if tt_kmode == 0 {
        tt_sg_add(g);
        tt_nkill = tt_inc(tt_nkill);
        return 0;
    }
    let q = tt_sgq(g);
    if q < CT_SG {
        tt_kk[q >> 6] = tt_kk[q >> 6] | tt_bitq(q);
    }
    if tt_dbgg != 0 && tt_dbgg == g + 1 {
        cx_puts(tt_m_kl, 32);
        cx_put_sym(g);
        put(' ');
        cx_put_sym(sf_fs(tt_cur));
        put('\n');
    }
    return 0;
}

var tt_m_kl: [u8; 32] = "cttaint kills: ";
var tt_m_kp: [u8; 32] = "cttaint part: ";

// Global g of unit u (0: elements, 1: bytes) has the bits b written at
// this block level; killed when they make f.
fn tt_kpart(g: u64, u: u64, b: u64, f: u64) -> u64 {
    if tt_dbgg != 0 && tt_dbgg == g + 1 {
        cx_puts(tt_m_kp, 32);
        cx_put_sym(sf_fs(tt_cur));
        put(' ');
        put_num(b);
        put(' ');
        put_num(tt_kdep);
        put('\n');
    }
    let j = 0;
    while j < tt_nkp && j < CT_KP fuel CT_KP {
        if kp_g[j] == g && kp_u[j] == u && kp_d[j] == tt_kdep {
            if kp_b[j] != f && (kp_b[j] | b) == f {
                tt_kill(g);
            }
            kp_b[j] = kp_b[j] | b;
            return 0;
        }
        j = j + 1;
    }
    let n = tt_nkp;
    if n >= CT_KP {
        return 0;
    }
    kp_g[n] = g;
    kp_u[n] = u;
    kp_b[n] = b;
    kp_d[n] = tt_kdep;
    tt_nkp = n + 1;
    if b == f {
        tt_kill(g);
    }
    return 0;
}

var tt_m_op: [u8; 32] = "cttaint opens: ";
var tt_dbgg: u64;

// argv k into tt_dbg (through ctx86's cx_arg, then argv 1 back there):
// its length, or 0 past 120 bytes.
fn tt_argvk(k: u64) -> u64 {
    let n = cx_argv(k);
    if n > 120 {
        cx_argv(1);
        return 0;
    }
    let i = 0;
    while i < n && i < 128 fuel 128 {
        tt_dbg[i] = cx_arg[i];
        i = i + 1;
    }
    cx_argv(1);
    return n;
}

// ctx86 LIST -v FN G: G's symbol + 1 (the functions that read it before a
// kill are listed).
fn tt_dbg_sym() -> u64 {
    let n = tt_argvk(4);
    if n == 0 || n > 120 {
        return 0;
    }
    let k = 0;
    while k < n && k < 128 fuel 128 {
        en_nbuf[k] = tt_dbg[k];
        k = k + 1;
    }
    return wadd(sym_intern(2, 0, n), 1);
}

// The current function reads scratch global g here.
fn tt_kread(g: u64) -> u64 {
    if tt_kmode == 4 {
        // an alias walk: only its global matters
        let q4 = tt_sgq(g);
        if g == tt_kag && q4 < CT_SG && !tt_khas(q4) && tt_kar == 0 {
            tt_kar = 1;
        }
        return 0;
    }
    if tt_kmode != 2 {
        return 0;
    }
    let q = tt_sgq(g);
    if q >= CT_SG || tt_khas(q) {
        return 0;
    }
    if tt_dbgg != 0 && tt_dbgg == g + 1 {
        cx_puts(tt_m_op, 32);
        cx_put_sym(g);
        put(' ');
        cx_put_sym(sf_fs(tt_cur));
        put(' ');
        put_num(tt_kround);
        put('\n');
    }
    let x = tt_sgw(tt_cur, q >> 6);
    let b = tt_bitq(q);
    if (tt_op[x] & b) == 0 {
        tt_op[x] = tt_op[x] | b;
        tt_kchg = 1;
    }
    return 0;
}

// A call of function g here: what it opens and is not killed yet is
// opened here; what it kills is killed after it.
fn tt_kcall(g: u64) -> u64 {
    let w = 0;
    while w < CT_SGW fuel CT_SGW {
        let x = tt_sgw(g, w);
        if tt_kmode == 2 {
            let o = (tt_op[x] | tt_kk[w]) ^ tt_kk[w];
            let y = tt_sgw(tt_cur, w);
            if (tt_op[y] | o) != tt_op[y] {
                tt_op[y] = tt_op[y] | o;
                tt_kchg = 1;
            }
        } else if tt_kmode == 4 {
            let q4 = tt_sgq(tt_kag);
            if q4 < CT_SG && (q4 >> 6) == w && ((((tt_op[x] | tt_kk[w]) ^ tt_kk[w]) >> (q4 & 63)) & 1) == 1 {
                tt_kar = 1;
            }
        }
        tt_kk[w] = tt_kk[w] | tt_kl[x];
        w = w + 1;
    }
    return 0;
}

// ---- alias walks ----
//
// A call that passes a scratch global's address (G, bufaddr(G), a K4
// pointer to it, or in an alias walk the parameter bound to it) as
// argument k reads it only where the callee, walked with parameter k
// bound to G (an alias walk of the triple (callee, k, G)), uses the
// parameter before a kill of G: xmd3_h(.., s2out, ..) reads its digest
// through so only after its sha256_final. Triples are a least fixed point
// with the opens. "// ct-reset: p: why" above a fn names a parameter
// whose memory every call overwrites in full (a JIT's output, declared):
// passing a global there kills it.

const CT_TQ = 32768;
var tq_f: [u64; CT_TQ];
var tq_k: [u64; CT_TQ];
var tq_g: [u64; CT_TQ];
var tq_r: [u8; CT_TQ];
var tq_h: [u64; CT_TQ];
@capacity(CT_TQ, fatal) var tt_ntq: u64;
var tt_kak: u64;
var tt_kag: u64;
var tt_kar: u64;
// Per function: its "// ct-reset:" parameters.
var tt_rstm: [u64; MAX_FN];

// 1 + the global the argument tokens a..b alias (see above), or 0.
fn tt_kalias_of(a: u64, b: u64) -> u64 {
    if a >= MAX_TOK - 4 {
        return 0;
    }
    if b == a + 1 && tt_id(a) {
        let s = sf_ts(a);
        let k = tt_isl[s];
        if k == 0 && tt_sgid[s] != 0 && tt_is_arr(s) {
            return s + 1;
        }
        if k == 1 {
            let pa = tt_pal[s];
            if pa != 0 && pa != CT_PAL_NO && pa <= SYM_CAP && tt_sgid[pa - 1] != 0 {
                return pa;
            }
        }
        if k == 2 && tt_kmode == 4 && tt_pk[s] == tt_kak && tt_kag < SYM_CAP {
            return tt_kag + 1;
        }
        return 0;
    }
    if b == a + 4 && sf_iskw(a, S_BUFADDR) && tt_isp(a + 1, P_LP) && tt_id(a + 2) && tt_isp(a + 3, P_RP) {
        let s = sf_ts(a + 2);
        if tt_isl[s] == 0 && tt_sgid[s] != 0 {
            return s + 1;
        }
    }
    return 0;
}

// The triple (f, k, g)'s index + 1, added (its result 0) when new.
fn tt_tq(f: u64, k: u64, g: u64) -> u64 {
    let h = (wmul(f, 1000003) ^ wmul(k, 7919) ^ wmul(g, 104729)) & (CT_TQ - 1);
    let n = 0;
    while n < CT_TQ fuel CT_TQ {
        let x = tq_h[h];
        if x == 0 {
            let j = tt_ntq;
            if j >= CT_TQ - 1 {
                return 0;
            }
            tq_f[j] = f;
            tq_k[j] = k;
            tq_g[j] = g;
            tq_r[j] = 0;
            tq_h[h] = j + 1;
            tt_ntq = j + 1;
            tt_kchg = 1;
            return j + 1;
        }
        if x <= CT_TQ && tq_f[x - 1] == f && tq_k[x - 1] == k && tq_g[x - 1] == g {
            return x;
        }
        h = (h + 1) & (CT_TQ - 1);
        n = n + 1;
    }
    return 0;
}

// The call of function g whose '(' is at lp: its arguments in order (an
// alias argument is no read by itself), then what the aliases make the
// callee read, then the call.
var ka_k: [u64; 2112];
var ka_g: [u64; 2112];

@rec(64) fn tt_kargs(dep: u64, g: u64, lp: u64) -> u64 {
    if dep == 0 || dep > 64 {
        return 0;
    }
    let base = dep * CT_NP2;
    let c = sf_match(lp);
    let x = wadd(lp, 1);
    let k = 0;
    let na = 0;
    let st = 0;
    // up to CT_NP2 aliased arguments: (position, global + 1)
    while x < c && x < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        let y = tt_arg_end(x, c);
        let ag = tt_kalias_of(x, y);
        if ag != 0 && na < CT_NP2 {
            ka_k[base + na] = k;
            ka_g[base + na] = ag;
            na = na + 1;
        } else {
            tt_kr_d(dep - 1, x, y);
        }
        k = wadd(k, 1);
        x = wadd(y, 1);
    }
    let j = 0;
    while j < na && j < CT_NP2 fuel CT_NP2 {
        let pk = ka_k[base + j];
        let ag = ka_g[base + j];
        if ag != 0 && ag <= SYM_CAP {
            let rst = 0;
            if pk < 64 && g < MAX_FN {
                rst = (tt_rstm[g] >> pk) & 1;
            }
            if rst == 0 && tt_kmode >= 2 {
                let q = tt_tq(g, pk, ag - 1);
                if q == 0 || q > CT_TQ || tq_r[q - 1] != 0 {
                    tt_kread(ag - 1);
                }
            }
        }
        j = j + 1;
    }
    tt_kcall(g);
    j = 0;
    while j < na && j < CT_NP2 fuel CT_NP2 {
        let pk = ka_k[base + j];
        let ag = ka_g[base + j];
        if ag != 0 && ag <= SYM_CAP && pk < 64 && g < MAX_FN && ((tt_rstm[g] >> pk) & 1) == 1 {
            tt_kill(ag - 1);
        }
        j = j + 1;
    }
    return 0;
}

// Walk every triple (mode 4); a result that turns 1 is a change.
fn tt_kalias_round() -> u64 {
    let j = 0;
    while j < tt_ntq && j < CT_TQ fuel CT_TQ {
        if tq_r[j] == 0 {
            tt_kmode = 4;
            tt_kak = tq_k[j];
            tt_kag = tq_g[j];
            tt_kar = 0;
            tt_kwalk(tq_f[j]);
            if tt_kar != 0 {
                tq_r[j] = 1;
                tt_kchg = 1;
            }
            tt_kmode = 2;
        }
        j = j + 1;
    }
    return 0;
}

// The reads and calls of tokens a..b in evaluation order (a call's
// arguments before the call).
fn tt_kr(a: u64, b: u64) -> u64 {
    return tt_kr_d(64, a, b);
}

@rec(64) fn tt_kr_d(dep: u64, a: u64, b: u64) -> u64 {
    if dep == 0 {
        return 0;
    }
    let t = a;
    let st = 0;
    while t < b && t < MAX_TOK - 3 && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(t, P_DOT) {
            t = t + 2;
        } else if tt_id(t) {
            let s = sf_ts(t);
            if tt_isl[s] == 1 || tt_isl[s] == 2 {
                // a K4 pointer, or the parameter an alias walk binds: a
                // use of it may read what it points to
                let ag = tt_kalias_of(t, t + 1);
                if ag != 0 {
                    tt_kread(ag - 1);
                }
                t = t + 1;
            } else if tt_isp(t + 1, P_LP) {
                let c = sf_match(t + 1);
                if s == S_BUFADDR && tt_id(t + 2) {
                    tt_kread(sf_ts(t + 2));
                } else if tt_is_fn(s) {
                    tt_kargs(dep - 1, sf_fn_of(s), t + 1);
                } else {
                    tt_kr_d(dep - 1, t + 2, c);
                }
                t = wadd(c, 1);
            } else {
                if tt_sgid[s] != 0 {
                    tt_kread(s);
                }
                t = t + 1;
            }
        } else {
            t = t + 1;
        }
    }
    return 0;
}

@total fn tt_after_stmt(u: u64) -> u64 {
    if u < 1 {
        return 0;
    }
    return tt_isp(u - 1, P_SEMI) || tt_isp(u - 1, P_LB) || tt_isp(u - 1, P_RB);
}

// The '{' a '}' at c closes, scanning back no further than tt_b0, or 0.
fn tt_kopen(c: u64) -> u64 {
    let d = 0;
    let u = c;
    while u > tt_b0 && u < MAX_TOK fuel MAX_TOK {
        if tt_isp(u, P_RB) {
            d = wadd(d, 1);
        } else if tt_isp(u, P_LB) {
            if d <= 1 {
                return u;
            }
            d = d - 1;
        }
        u = u - 1;
    }
    return 0;
}

// The constant the counter iv holds after the statement ending at the ';'
// at p: the nearest "iv = c;" or "let iv = c;" before it in the same block,
// with at most 8 statements between that do not name iv; or CT_NONE.
fn tt_kstart(iv: u64, p: u64) -> u64 {
    let e = p;
    let n = 0;
    while n < 8 && e > tt_b0 + 3 && e < MAX_TOK fuel 8 {
        n = n + 1;
        // the statement's first token
        let a = e;
        let k = 0;
        while a > tt_b0 && k < 4096 fuel 4096 {
            k = k + 1;
            let b = a - 1;
            if tt_isp(b, P_SEMI) || tt_isp(b, P_LB) || tt_isp(b, P_RB) {
                break;
            }
            a = b;
        }
        if e >= a + 3 && tt_id(e - 3) && sf_ts(e - 3) == iv && tt_isp(e - 2, P_EQ) && (e - 3 == a || (e - 4 == a && sf_iskw(a, S_LET))) {
            return tt_kconst(e - 1);
        }
        let u = a;
        let sq = 0;
        while u < e && u < MAX_TOK && sq < 4096 fuel 4096 {
            sq = sq + 1;
            if tt_id(u) && sf_ts(u) == iv {
                return CT_NONE;
            }
            u = u + 1;
        }
        if a <= tt_b0 + 1 || !tt_isp(a - 1, P_SEMI) {
            return CT_NONE;
        }
        e = a - 1;
    }
    return CT_NONE;
}

// The counting loop found by tt_k3form: its counter, the counter's value
// when it starts and its bound, and 1 + the global the body stores at the
// counter at its top level.
var tt_k3i: u64;
var tt_k3s: u64;
var tt_k3n: u64;
var tt_k3g: u64;

// Is the while at t (its '{' at lb) a counting loop "while i < N fuel F
// { ... i = i + 1; }" (N a literal or const, i assigned nowhere else in
// the body, no break, continue or return in it) whose counter starts at a
// known value: "i = c;" or "let i = c;" right before it, or the end of
// such a loop right before it (its bound, which it reaches: it starts no
// higher)?
@rec(4) fn tt_k3form(dep: u64, t: u64, lb: u64) -> u64 {
    if dep == 0 {
        return 0;
    }
    if t < 5 || t < tt_b0 + 4 || t >= MAX_TOK - 8 || lb >= MAX_TOK - 2 || !tt_isp(lb, P_LB) {
        return 0;
    }
    if !sf_iskw(t, S_WHILE) || !tt_id(t + 1) || !tt_isp(t + 2, P_LT) {
        return 0;
    }
    let iv = sf_ts(t + 1);
    if tt_isl[iv] != 1 {
        return 0;
    }
    let n = tt_kconst(t + 3);
    if n == CT_NONE {
        return 0;
    }
    if t + 4 != lb && !sf_iskw(t + 4, S_FUEL) {
        return 0;
    }
    let me = sf_match(lb);
    if me < lb + 8 || me >= MAX_TOK {
        return 0;
    }
    // the body's last statement: i = i + 1;
    let z = me - 6;
    if !tt_id(z) || sf_ts(z) != iv || !tt_isp(z + 1, P_EQ) || !tt_id(z + 2) || sf_ts(z + 2) != iv || !tt_isp(z + 3, P_PLUS) || sf_tk(z + 4) != TK_NUM || sf_tv(z + 4) != 1 || !tt_isp(z + 5, P_SEMI) {
        return 0;
    }
    if !tt_after_stmt(z) {
        return 0;
    }
    let g = 0;
    let d = 0;
    let u = lb + 1;
    while u < z && u < MAX_TOK - 5 fuel MAX_TOK {
        if sf_iskw(u, S_BREAK) || sf_iskw(u, S_CONTINUE) || sf_iskw(u, S_RETURN) {
            return 0;
        }
        if tt_isp(u, P_LB) {
            d = wadd(d, 1);
        } else if tt_isp(u, P_RB) {
            if d == 0 {
                return 0;
            }
            d = d - 1;
        } else if tt_id(u) && sf_ts(u) == iv && (sf_iskw(wsub(u, 1), S_LET) || (tt_isp(u + 1, P_EQ) && tt_after_stmt(u))) {
            return 0;
        } else if d == 0 && g == 0 && tt_id(u) && tt_after_stmt(u) && tt_isp(u + 1, P_LS) && tt_id(u + 2) && sf_ts(u + 2) == iv && tt_isp(u + 3, P_RS) && tt_isp(u + 4, P_EQ) {
            let s = sf_ts(u);
            if tt_isl[s] == 0 && tt_is_arr(s) {
                g = s + 1;
            }
        }
        u = u + 1;
    }
    // where the counter starts
    let st = CT_NONE;
    if tt_isp(t - 1, P_SEMI) {
        st = tt_kstart(iv, t - 1);
    } else if tt_isp(t - 1, P_RB) {
        let pl = tt_kopen(t - 1);
        if pl >= 6 {
            let pw = pl - 4;
            if !sf_iskw(pw, S_WHILE) {
                pw = pl - 6;
            }
            if sf_iskw(pw, S_WHILE) && tt_after_stmt(pw) && tt_k3form(dep - 1, pw, pl) && tt_k3i == iv && tt_k3s <= tt_k3n {
                st = tt_k3n;
            }
        }
    }
    if st == CT_NONE || st > n {
        return 0;
    }
    tt_k3i = iv;
    tt_k3s = st;
    tt_k3n = n;
    tt_k3g = g;
    return 1;
}

// K3 at the while at t whose '{' is lb: 1 + the global whose elements
// tt_k3s .. tt_k3n the loop overwrites, or 0.
fn tt_k3(t: u64, lb: u64) -> u64 {
    if !tt_k3form(4, t, lb) {
        return 0;
    }
    let g = tt_k3g;
    if g == 0 || g > SYM_CAP {
        return 0;
    }
    let n = tt_fpl(g - 1);
    if tt_k3n > tt_alen(g - 1) || tt_k3s >= tt_k3n {
        return 0;
    }
    if tt_k3s != 0 || tt_k3n != n {
        // part of it: only arrays of at most 64 elements are tracked so
        if n > 64 {
            return 0;
        }
    }
    return g;
}

// ---- K3: what a nest of counting loops overwrites ----
//
// For arrays of at most 64 elements, every iteration of a nest of counting
// loops with constant starts and bounds (tt_k3form; at most CT_KIT stores
// in all) is enumerated, and each top-level store G[e] = .. of a loop body
// has its index e (literals, consts and the nest's counters under + - * /
// % and parentheses) evaluated: the elements it overwrites.

const CT_KIT = 65536;
const CT_KG = 8;
var kn_s: [u64; 8];
var kn_v: [u64; 8];
var tt_nkn: u64;
var kg_g: [u64; CT_KG];
var kg_b: [u64; CT_KG];
var tt_nkg: u64;
var tt_kit: u64;
var tt_kerr: u64;
var tt_kep: u64;
var tt_keb: u64;

// The value of the index tokens from tt_kep to tt_keb at level lvl (0: a
// sum, 1: a product, 2: an operand); tt_kerr when it is not one.
@rec(24) fn tt_ke(dep: u64, lvl: u64) -> u64 {
    if dep == 0 {
        tt_kerr = 1;
        return 0;
    }
    if tt_kerr != 0 || tt_kep >= tt_keb || tt_kep >= MAX_TOK - 1 {
        tt_kerr = 1;
        return 0;
    }
    if lvl >= 2 {
        let t = tt_kep;
        if tt_isp(t, P_LP) {
            let c = sf_match(t);
            if c >= tt_keb {
                tt_kerr = 1;
                return 0;
            }
            let ob = tt_keb;
            tt_keb = c;
            tt_kep = t + 1;
            let v = tt_ke(dep - 1, 0);
            if tt_kep != c {
                tt_kerr = 1;
            }
            tt_keb = ob;
            tt_kep = c + 1;
            return v;
        }
        if tt_id(t) {
            let s = sf_ts(t);
            let j = 0;
            while j < tt_nkn && j < 8 fuel 8 {
                if kn_s[j] == s {
                    tt_kep = t + 1;
                    return kn_v[j];
                }
                j = j + 1;
            }
        }
        let v = tt_kconst(t);
        if v == CT_NONE {
            tt_kerr = 1;
            return 0;
        }
        tt_kep = t + 1;
        return v;
    }
    let v = tt_ke(dep - 1, lvl + 1);
    let n = 0;
    while tt_kerr == 0 && tt_kep < tt_keb && tt_kep < MAX_TOK && n < 64 fuel 64 {
        n = n + 1;
        let t = tt_kep;
        if lvl == 0 && (tt_isp(t, P_PLUS) || tt_isp(t, P_MINUS)) {
            tt_kep = t + 1;
            let w = tt_ke(dep - 1, 1);
            if tt_isp(t, P_PLUS) {
                if v > 65536 || w > 65536 {
                    tt_kerr = 1;
                    return 0;
                }
                v = v + w;
            } else {
                if w > v {
                    tt_kerr = 1;
                    return 0;
                }
                v = v - w;
            }
        } else if lvl == 1 && (tt_isp(t, P_STAR) || tt_isp(t, P_SLASH) || tt_isp(t, P_PCT)) {
            tt_kep = t + 1;
            let w = tt_ke(dep - 1, 2);
            if tt_isp(t, P_STAR) {
                if v > 65536 || w > 65536 {
                    tt_kerr = 1;
                    return 0;
                }
                v = v * w;
            } else {
                if w == 0 {
                    tt_kerr = 1;
                    return 0;
                }
                if tt_isp(t, P_SLASH) {
                    v = v / w;
                } else {
                    v = v % w;
                }
            }
        } else {
            return v;
        }
    }
    return v;
}

// Element v of global g overwritten (when g has at most 64 elements).
fn tt_kn_bit(g: u64, v: u64) -> u64 {
    let n = tt_fpl(g);
    if n > 64 || v >= n {
        tt_kerr = 1;
        return 0;
    }
    let j = 0;
    while j < tt_nkg && j < CT_KG fuel CT_KG {
        if kg_g[j] == g {
            kg_b[j] = kg_b[j] | (1 << v);
            return 0;
        }
        j = j + 1;
    }
    let k = tt_nkg;
    if k >= CT_KG {
        tt_kerr = 1;
        return 0;
    }
    kg_g[k] = g;
    kg_b[k] = 1 << v;
    tt_nkg = k + 1;
    return 0;
}

// Enumerate the counting loop at t ('{' at lb): every iteration of its
// body's top-level stores and nested counting loops.
@rec(4) fn tt_knest(dep: u64, t: u64, lb: u64) -> u64 {
    if dep == 0 {
        tt_kerr = 1;
        return 0;
    }
    if !tt_k3form(4, t, lb) {
        tt_kerr = 1;
        return 0;
    }
    let iv = tt_k3i;
    let st = tt_k3s;
    let n = tt_k3n;
    let me = sf_match(lb);
    let c = tt_nkn;
    if c >= 8 || me >= MAX_TOK || n > 4096 || lb >= MAX_TOK - 2 {
        tt_kerr = 1;
        return 0;
    }
    kn_s[c] = iv;
    tt_nkn = c + 1;
    let v = st;
    while v < n && tt_kerr == 0 fuel 4096 {
        kn_v[c] = v;
        let u = lb + 1;
        let sq = 0;
        while u < me && tt_kerr == 0 && u < MAX_TOK - 5 && sq < MAX_TOK fuel MAX_TOK {
            sq = sq + 1;
            if tt_isp(u, P_LB) {
                u = wadd(sf_match(u), 1);
            } else if tt_after_stmt(u) && sf_iskw(u, S_WHILE) {
                let l2 = tt_cond_lb(u + 1);
                if l2 >= me {
                    tt_kerr = 1;
                    return 0;
                }
                tt_knest(dep - 1, u, l2);
                u = wadd(sf_match(l2), 1);
            } else if tt_after_stmt(u) && tt_id(u) && tt_isp(u + 1, P_LS) && tt_isl[sf_ts(u)] == 0 && tt_is_arr(sf_ts(u)) {
                let cs = sf_match(u + 1);
                if cs < me && tt_isp(cs + 1, P_EQ) {
                    tt_kit = wadd(tt_kit, 1);
                    if tt_kit > CT_KIT {
                        tt_kerr = 1;
                        return 0;
                    }
                    tt_kep = u + 2;
                    tt_keb = cs;
                    let x = tt_ke(24, 0);
                    if tt_kerr == 0 && tt_kep == cs {
                        tt_kn_bit(sf_ts(u), x);
                    }
                    // an index the nest cannot evaluate: not this global
                    tt_kerr = 0;
                }
                u = wadd(cs, 1);
            } else {
                u = u + 1;
            }
        }
        v = v + 1;
    }
    tt_nkn = c;
    return 0;
}

// Queue a kill (bits 0: all of g) for when the body at depth d closes.
fn tt_kq(g: u64, b: u64, d: u64) -> u64 {
    let n = tt_nkq;
    if n >= CT_KP {
        return 0;
    }
    kq_g[n] = g;
    kq_b[n] = b;
    kq_d[n] = d;
    tt_nkq = n + 1;
    return 0;
}

// The kills of the loop at t ('{' at lb) when its body closes: K3 over a
// whole array, or what enumerating the nest overwrites.
fn tt_kloop(t: u64, lb: u64) -> u64 {
    let d = wadd(tt_kdep, 1);
    let g = tt_k3(t, lb);
    if g != 0 && g <= SYM_CAP && tt_k3s == 0 && tt_k3n >= tt_fpl(g - 1) {
        tt_kq(g - 1, 0, d);
    } else {
        g = 0;
    }
    tt_nkn = 0;
    tt_nkg = 0;
    tt_kit = 0;
    tt_kerr = 0;
    tt_knest(4, t, lb);
    let j = 0;
    while j < tt_nkg && j < CT_KG fuel CT_KG {
        let h = kg_g[j];
        if g == 0 || h != g - 1 {
            tt_kq(h, kg_b[j], d);
        }
        j = j + 1;
    }
    return 0;
}

// The let-locals of the current function assigned only bufaddr(G) (K4).
fn tt_kpal() -> u64 {
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 8 fuel MAX_TOK {
        if sf_iskw(t, S_LET) && tt_id(t + 1) {
            let p = sf_ts(t + 1);
            if tt_pal[p] != 0 {
                tt_pal[p] = CT_PAL_NO;
            } else if tt_isp(t + 2, P_EQ) && sf_iskw(t + 3, S_BUFADDR) && tt_isp(t + 4, P_LP) && tt_id(t + 5) && tt_isp(t + 6, P_RP) && tt_isp(t + 7, P_SEMI) && tt_is_arr(sf_ts(t + 5)) {
                tt_pal[p] = sf_ts(t + 5) + 1;
            } else {
                tt_pal[p] = CT_PAL_NO;
            }
        } else if tt_id(t) && tt_isp(t + 1, P_EQ) && tt_after_stmt(t) && tt_isl[sf_ts(t)] == 1 {
            tt_pal[sf_ts(t)] = CT_PAL_NO;
        }
        t = t + 1;
    }
    return 0;
}

// The statement at t..e of the walk.
fn tt_kstmt(t: u64, e: u64) -> u64 {
    if t >= MAX_TOK - 8 {
        return 0;
    }
    let d = tt_kdep;
    if d >= CT_KD {
        fail_at(1, 0);
    }
    kb_ret[d] = 0;
    if sf_iskw(t, S_IF) {
        tt_knk = 1;
        if t < 1 || !sf_iskw(t - 1, S_ELSE) {
            // a new chain
            let w = 0;
            while w < CT_SGW fuel CT_SGW {
                tt_kja[d * CT_SGW + w] = 18446744073709551615;
                w = w + 1;
            }
            kb_fin[d] = 0;
        }
    } else if sf_iskw(t, S_ELSE) {
        tt_knk = 1;
        if !sf_iskw(t + 1, S_IF) {
            kb_fin[d] = 1;
        }
    }
    if sf_iskw(t, S_RETURN) {
        kb_ret[d] = 1;
        tt_kr(t + 1, e);
        let w = 0;
        while w < CT_SGW fuel CT_SGW {
            tt_kret[w] = tt_kret[w] & tt_kk[w];
            w = w + 1;
        }
        return 0;
    }
    if sf_iskw(t, S_WHILE) {
        tt_kr(t + 1, e);
        tt_kloop(t, e);
        return 0;
    }
    if sf_iskw(t, S_LET) && tt_id(t + 1) {
        let pa = tt_pal[sf_ts(t + 1)];
        if pa != 0 && pa != CT_PAL_NO {
            // let p = bufaddr(G): an address, read where p is used
            return 0;
        }
    }
    if !tt_id(t) {
        return tt_kr(t, e);
    }
    let s = sf_ts(t);
    if tt_isl[s] == 0 && tt_is_arr(s) && tt_isp(t + 1, P_LS) {
        let c = sf_match(t + 1);
        if c < e && c < MAX_TOK - 2 && tt_isp(c + 1, P_EQ) {
            tt_kr(t + 2, c);
            tt_kr(c + 2, e);
            if c == t + 3 {
                let v = tt_kconst(t + 2);
                let n = tt_fpl(s);
                if v != CT_NONE && n <= 64 && v < n {
                    tt_kpart(s, 0, 1 << v, tt_ones(n));
                }
            }
            return 0;
        }
    }
    if tt_isl[s] == 0 && tt_is_gv(s) && !tt_is_arr(s) && tt_isp(t + 1, P_EQ) {
        tt_kr(t + 2, e);
        if tt_kmode != 0 {
            tt_kill(s);
        }
        return 0;
    }
    if (s == S_STORE64 || s == S_STORE8) && tt_isp(t + 1, P_LP) {
        let c = sf_match(t + 1);
        let p = t + 2;
        let pa = 0;
        if tt_id(p) && tt_isl[sf_ts(p)] == 1 {
            pa = tt_pal[sf_ts(p)];
        }
        if pa != 0 && pa != CT_PAL_NO && pa <= SYM_CAP {
            // the address is no read: only the value stored
            tt_kr(wadd(tt_arg_end(p, c), 1), c);
        } else {
            tt_kr(t + 2, c);
        }
        if tt_id(p) && tt_isl[sf_ts(p)] == 1 {
            if pa != 0 && pa != CT_PAL_NO && pa <= SYM_CAP {
                let g = pa - 1;
                let off = CT_NONE;
                if tt_isp(p + 1, P_COMMA) {
                    off = 0;
                } else if tt_isp(p + 1, P_PLUS) && tt_isp(p + 3, P_COMMA) {
                    off = tt_kconst(p + 2);
                }
                let w = 1;
                if s == S_STORE64 {
                    w = 8;
                }
                let sz = 65;
                let al = tt_alen(g);
                if al <= 64 {
                    if tt_aesz(g) == 1 {
                        sz = al;
                    } else {
                        sz = al * 8;
                    }
                }
                if off != CT_NONE && sz <= 64 && off < 64 && off + w <= sz {
                    tt_kpart(g, 1, tt_ones(w) << off, tt_ones(sz));
                }
            }
        }
        tt_kr(wadd(c, 1), e);
        return 0;
    }
    return tt_kr(t, e);
}

// Walk function i's body: register what kills overwrite (mode 0), find
// what it kills on every path (mode 1) or what it opens (mode 2).
fn tt_kwalk(i: u64) -> u64 {
    tt_nosg = 1;
    tt_begin(i);
    tt_nosg = 0;
    tt_kpal();
    let w = 0;
    while w < CT_SGW fuel CT_SGW {
        // a declared reset begins the new instance on entry
        tt_kk[w] = tt_kd[tt_sgw(i, w)];
        tt_kret[w] = 18446744073709551615;
        w = w + 1;
    }
    tt_kdep = 0;
    tt_nkp = 0;
    tt_nkq = 0;
    tt_knk = 0;
    kb_kind[0] = 0;
    kb_fin[0] = 0;
    let t = tt_b0;
    let st = 0;
    while t < tt_b1 && t < MAX_TOK - 8 && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(t, P_LB) {
            let d = tt_kdep;
            if d + 1 >= CT_KD {
                fail_at(1, 0);
            }
            w = 0;
            while w < CT_SGW fuel CT_SGW {
                tt_ks[d * CT_SGW + w] = tt_kk[w];
                w = w + 1;
            }
            tt_kdep = d + 1;
            kb_kind[d + 1] = tt_knk;
            kb_ret[d + 1] = 0;
            tt_knk = 0;
            t = t + 1;
        } else if tt_isp(t, P_RB) {
            let d = tt_kdep;
            if d == 0 || d >= CT_KD {
                fail_at(1, 0);
            }
            // an if arm: what it kills joins the chain's (an arm that
            // returns does not reach the join)
            let arm = kb_kind[d] == 1;
            let aret = kb_ret[d] != 0;
            let more = t + 1 < MAX_TOK && sf_iskw(t + 1, S_ELSE);
            w = 0;
            while w < CT_SGW fuel CT_SGW {
                let ka = tt_kk[w];
                if aret {
                    ka = 18446744073709551615;
                }
                let x = (d - 1) * CT_SGW + w;
                if arm {
                    tt_kja[x] = tt_kja[x] & ka;
                }
                tt_kk[w] = tt_ks[x];
                if arm && !more && kb_fin[d - 1] != 0 {
                    tt_kk[w] = tt_kk[w] | tt_kja[x];
                }
                w = w + 1;
            }
            if arm && !more {
                kb_fin[d - 1] = 0;
            }
            tt_kdep = d - 1;
            // the closed block's partial kills end with it
            let j = 0;
            let k = 0;
            while j < tt_nkp && j < CT_KP fuel CT_KP {
                if kp_d[j] < d && k < CT_KP {
                    kp_g[k] = kp_g[j];
                    kp_u[k] = kp_u[j];
                    kp_b[k] = kp_b[j];
                    kp_d[k] = kp_d[j];
                    k = k + 1;
                }
                j = j + 1;
            }
            tt_nkp = k;
            // the kills of the loop whose body closes here
            j = 0;
            k = 0;
            let nq = tt_nkq;
            while j < nq && j < CT_KP fuel CT_KP {
                if kq_d[j] == d {
                    let g = kq_g[j];
                    if kq_b[j] == 0 {
                        tt_kill(g);
                    } else {
                        tt_kpart(g, 0, kq_b[j], tt_ones(tt_fpl(g)));
                    }
                } else if k < CT_KP {
                    kq_g[k] = kq_g[j];
                    kq_b[k] = kq_b[j];
                    kq_d[k] = kq_d[j];
                    k = k + 1;
                }
                j = j + 1;
            }
            tt_nkq = k;
            t = t + 1;
        } else if tt_stmt_start(t) {
            let e = tt_stmt_end(t, tt_b1);
            tt_kstmt(t, e);
            if e > t {
                t = e;
            } else {
                t = t + 1;
            }
        } else {
            t = t + 1;
        }
    }
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        tt_pal[s] = 0;
        k = k + 1;
    }
    if tt_kmode == 1 {
        w = 0;
        while w < CT_SGW fuel CT_SGW {
            let v = tt_kk[w] & tt_kret[w];
            let x = tt_sgw(i, w);
            if (tt_kl[x] | v) != tt_kl[x] {
                tt_kl[x] = tt_kl[x] | v;
                tt_kchg = 1;
            }
            w = w + 1;
        }
    }
    return 0;
}

// "// ct-reset: G ...: why" above function i: every call of it kills those
// globals (an escape, counted per global).
fn tt_resets(i: u64) -> u64 {
    let ft = sf_ft(i);
    if ft < 2 {
        return 0;
    }
    let a = tt_ann_above(sf_tl(ft - 2), CT_LN_RESET);
    if a == 0 || a > CT_NA {
        return 0;
    }
    let p = an_off[a - 1];
    let e = an_end[a - 1];
    let n = 0;
    while p < e && p < MAX_SRC && n < 64 fuel 64 {
        n = n + 1;
        while p < e && p < MAX_SRC && (src[p] == ' ' || src[p] == '\t') fuel MAX_SRC {
            p = p + 1;
        }
        if p >= e || p >= MAX_SRC || src[p] == ':' {
            return 0;
        }
        let w = p;
        while p < e && p < MAX_SRC && is_word_byte(src[p]) fuel MAX_SRC {
            p = p + 1;
        }
        if p == w {
            return 0;
        }
        let g = sym_intern(0, w, p);
        let pk = tt_param_pos(i, g);
        if pk < 64 {
            tt_rstm[i] = tt_rstm[i] | (1 << pk);
            tt_nreset = tt_inc(tt_nreset);
        } else if g < SYM_CAP && gv_def[g] != 0 {
            tt_sg_add(g);
            let q = tt_sgq(g);
            if q < CT_SG {
                let x = tt_sgw(i, q >> 6);
                tt_kl[x] = tt_kl[x] | tt_bitq(q);
                tt_kd[x] = tt_kd[x] | tt_bitq(q);
                tt_nreset = tt_inc(tt_nreset);
            }
        }
    }
    return 0;
}

var tt_m_path: [u8; 32] = "cttaint open path: ";

// ctx86 LIST -v FN G: from every root that opens G, a chain of callees
// that open it, down to one that reads it.
fn tt_dbg_paths(n: u64) -> u64 {
    let g = wsub(tt_dbgg, 1);
    let q = tt_sgq(g);
    if q >= CT_SG {
        return 0;
    }
    let i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        if tt_called[i] == 0 && ((tt_op[tt_sgw(i, q >> 6)] >> (q & 63)) & 1) == 1 {
            cx_puts(tt_m_path, 32);
            let f = i;
            let d = 0;
            while d < 40 fuel 40 {
                cx_put_sym(sf_fs(f));
                put(' ');
                tt_nosg = 1;
                tt_begin(f);
                tt_nosg = 0;
                let nx = MAX_FN;
                let t = tt_b0;
                while t < tt_b1 && t < MAX_TOK - 1 && nx == MAX_FN fuel MAX_TOK {
                    if tt_id(t) && tt_isp(t + 1, P_LP) && tt_isl[sf_ts(t)] == 0 && tt_is_fn(sf_ts(t)) {
                        let h = sf_fn_of(sf_ts(t));
                        if h != f && ((tt_op[tt_sgw(h, q >> 6)] >> (q & 63)) & 1) == 1 {
                            nx = h;
                        }
                    }
                    t = t + 1;
                }
                if nx == MAX_FN {
                    break;
                }
                f = nx;
                d = d + 1;
            }
            put('\n');
        }
        i = i + 1;
    }
    return 0;
}

// ---- footprints ----
//
// An array whose every access in the program is at a constant index below
// F, or at the counter of a counting loop (tt_k3form) whose bound is at
// most F inside that loop's body (the counter is below its bound there:
// only the body's last statement assigns it), and whose address is never
// taken, has footprint F: a kill need only overwrite its first F elements.

// Per symbol: 1 + its footprint, or CT_NONE (an access the rule does not
// bound).
var tt_fpm: [u64; SYM_CAP];
// Per token: 1 when a counting loop bounds the index of the access there.
var tt_fpok: [u8; MAX_TOK];

fn tt_fp_note(g: u64, v: u64) -> u64 {
    if g >= SYM_CAP || tt_fpm[g] == CT_NONE {
        return 0;
    }
    if v == CT_NONE || v >= 4096 {
        tt_fpm[g] = CT_NONE;
        return 0;
    }
    if tt_fpm[g] < v + 1 {
        tt_fpm[g] = v + 1;
    }
    return 0;
}

fn tt_fp_fn(i: u64) -> u64 {
    tt_nosg = 1;
    tt_begin(i);
    tt_nosg = 0;
    // the counting loops' bounded accesses
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 8 fuel MAX_TOK {
        if sf_iskw(t, S_WHILE) && tt_after_stmt(t) {
            let lb = tt_cond_lb(t + 1);
            if lb < tt_b1 && tt_k3form(4, t, lb) {
                let iv = tt_k3i;
                let nb = tt_k3n;
                let me = sf_match(lb);
                let u = lb + 1;
                let sq = 0;
                while u < me && u < MAX_TOK - 4 && sq < MAX_TOK fuel MAX_TOK {
                    sq = sq + 1;
                    if tt_id(u) && tt_isp(u + 1, P_LS) && tt_id(u + 2) && sf_ts(u + 2) == iv && tt_isp(u + 3, P_RS) && !tt_isp(u - 1, P_DOT) {
                        let g = sf_ts(u);
                        if tt_isl[g] == 0 && tt_is_arr(g) && nb >= 1 {
                            tt_fpok[u] = 1;
                            tt_fp_note(g, nb - 1);
                        }
                    }
                    u = u + 1;
                }
            }
        }
        t = t + 1;
    }
    // every other mention
    t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 4 fuel MAX_TOK {
        if t >= 1 && tt_id(t) && !tt_isp(t - 1, P_DOT) {
            let g = sf_ts(t);
            if tt_isl[g] == 0 && tt_is_arr(g) && tt_fpok[t] == 0 {
                if tt_isp(t + 1, P_LS) && tt_isp(t + 3, P_RS) {
                    tt_fp_note(g, tt_kconst(t + 2));
                } else {
                    tt_fp_note(g, CT_NONE);
                }
            }
        }
        t = t + 1;
    }
    return 0;
}

// Global g's elements a kill must overwrite: its footprint, else its
// length.
fn tt_fpl(g: u64) -> u64 {
    let n = tt_alen(g);
    if g >= SYM_CAP {
        return n;
    }
    let f = tt_fpm[g];
    if f != 0 && f != CT_NONE && f - 1 < n {
        return f - 1;
    }
    return n;
}

// The scratch globals: phase 1's function-private globals, the declared
// resets and every global a kill overwrites; then the kills (mode 1) and
// the opens (mode 2), each to its least fixed point.
fn tt_scratch(n: u64) -> u64 {
    let c = 0;
    while c < tt_npg && c < CT_CL fuel CT_CL {
        tt_sg_add(pg_s[c]);
        c = c + 1;
    }
    let i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        tt_npf[i] = tt_count_params(i);
        tt_resets(i);
        tt_fp_fn(i);
        i = i + 1;
    }
    if argc() > 4 {
        tt_dbgg = tt_dbg_sym();
    }
    tt_kmode = 0;
    i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        tt_kwalk(i);
        i = i + 1;
    }
    if tt_nsg == 0 {
        return 0;
    }
    tt_kmode = 1;
    tt_kchg = 1;
    if argc() > 4 {
        tt_dbgg = tt_dbg_sym();
    }
    let r = 0;
    while tt_kchg && r < CT_ROUNDS fuel CT_ROUNDS {
        tt_kchg = 0;
        r = r + 1;
        i = 0;
        while i < n && i < MAX_FN fuel MAX_FN {
            tt_kwalk(i);
            i = i + 1;
        }
    }
    tt_kround = r;
    tt_kmode = 2;
    tt_kchg = 1;
    if argc() > 4 {
        tt_dbgg = tt_dbg_sym();
    }
    r = 0;
    while tt_kchg && r < CT_ROUNDS fuel CT_ROUNDS {
        tt_kchg = 0;
        r = r + 1;
        i = 0;
        while i < n && i < MAX_FN fuel MAX_FN {
            tt_kwalk(i);
            i = i + 1;
        }
        tt_kalias_round();
    }
    tt_oround = r;
    if tt_dbgg != 0 {
        tt_dbg_paths(n);
    }
    // a scratch global some root (a function nothing calls: main) opens
    // has every call tree's state flowing into it: it gains nothing over
    // one program-wide flag, so it is one (demoted), and the opens are
    // computed again without it
    let nd = 0;
    i = 0;
    while i < n && i < MAX_FN fuel MAX_FN {
        if tt_called[i] == 0 {
            let w = 0;
            while w < CT_SGW fuel CT_SGW {
                let v = tt_op[tt_sgw(i, w)];
                let b = 0;
                while v != 0 && b < 64 fuel 64 {
                    if ((v >> b) & 1) == 1 {
                        v = v ^ (1 << b);
                        let q = w * 64 + b;
                        if q < tt_nsg {
                            let g = sg_sym[q];
                            if g < SYM_CAP && tt_sgid[g] != 0 {
                                tt_sgid[g] = 0;
                                nd = wadd(nd, 1);
                            }
                        }
                    }
                    b = b + 1;
                }
                w = w + 1;
            }
        }
        i = i + 1;
    }
    tt_ndemote = nd;
    if nd != 0 {
        let x = 0;
        while x < n && x < MAX_FN fuel MAX_FN {
            let w = 0;
            while w < CT_SGW fuel CT_SGW {
                tt_op[tt_sgw(x, w)] = 0;
                w = w + 1;
            }
            x = x + 1;
        }
        // (the triples again, from nothing)
        let j = 0;
        while j < tt_ntq && j < CT_TQ fuel CT_TQ {
            tq_r[j] = 0;
            j = j + 1;
        }
        tt_kchg = 1;
        r = 0;
        while tt_kchg && r < CT_ROUNDS fuel CT_ROUNDS {
            tt_kchg = 0;
            r = r + 1;
            i = 0;
            while i < n && i < MAX_FN fuel MAX_FN {
                tt_kwalk(i);
                i = i + 1;
            }
            tt_kalias_round();
        }
        tt_oround = tt_oround + r;
    }
    tt_kmode = 3;
    return 0;
}

// ---- scratch locals in the summaries ----

fn tt_sg_note(g: u64, k: u64) -> u64 {
    if g >= SYM_CAP || tt_isl[g] == 4 {
        return 0;
    }
    let v = 0;
    if k < CT_NP {
        v = tt_bit(k, 0) | tt_bit(k, 1);
    } else if k != CT_NONE {
        // more pseudo-parameters than positions: the state it was entered
        // with is taken as secret
        v = CT_C;
        tt_vover = tt_inc(tt_vover);
    }
    if tt_isl[g] != 0 {
        // shadowed by a local of the same name
        let q = tt_sgq(g);
        if q >= CT_SG || sg_sha[q] != 0 {
            return 0;
        }
        let n = tt_nshl;
        if n >= CT_SG {
            fail_at(1, 0);
        }
        sg_shl[n] = q;
        tt_nshl = n + 1;
        sg_sha[q] = 1;
        sg_shs[q] = v;
        sg_shp[q] = v;
        sg_shk[q] = k;
        return 0;
    }
    tt_note_local(g, 4);
    tt_pk[g] = k;
    tt_ls[g] = v;
    tt_lp[g] = v;
    return 0;
}

// The shadowed view of scratch global g, or CT_SG when it has none.
fn tt_shq(g: u64) -> u64 {
    let q = tt_sgq(g);
    if q < CT_SG && sg_sha[q] != 0 {
        return q;
    }
    return CT_SG;
}

// The scratch locals of function i (tt_begin, np its parameters): what it
// opens, each with its pseudo-parameter, what it names, what its callees
// open or change; then its marks.
fn tt_sg_begin(i: u64, np: u64) -> u64 {
    let j = 0;
    let w = 0;
    while w < CT_SGW fuel CT_SGW {
        let v = tt_op[tt_sgw(i, w)];
        let b = 0;
        while v != 0 && b < 64 fuel 64 {
            if ((v >> b) & 1) == 1 {
                v = v ^ (1 << b);
                let q = w * 64 + b;
                if q < tt_nsg {
                    tt_sg_note(sg_sym[q], wadd(np, j));
                }
                j = wadd(j, 1);
            }
            b = b + 1;
        }
        w = w + 1;
    }
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 1 fuel MAX_TOK {
        if t >= 1 && tt_id(t) && !tt_isp(t - 1, P_DOT) {
            let s = sf_ts(t);
            if tt_isl[s] == 0 {
                if tt_sgid[s] != 0 {
                    tt_sg_note(s, CT_NONE);
                } else if tt_isp(t + 1, P_LP) && tt_is_fn(s) {
                    let g = sf_fn_of(s);
                    w = 0;
                    while w < CT_SGW fuel CT_SGW {
                        let v = tt_op[tt_sgw(g, w)];
                        let b = 0;
                        while v != 0 && b < 64 fuel 64 {
                            if ((v >> b) & 1) == 1 {
                                v = v ^ (1 << b);
                                let q = w * 64 + b;
                                if q < tt_nsg {
                                    tt_sg_note(sg_sym[q], CT_NONE);
                                }
                            }
                            b = b + 1;
                        }
                        w = w + 1;
                    }
                    let c = tt_mmh[g];
                    let n = 0;
                    while c != 0 && n < CT_CL fuel CT_CL {
                        if c > CT_CL {
                            fail_at(1, 0);
                        }
                        tt_sg_note(mm_g[c - 1], CT_NONE);
                        c = mm_nx[c - 1];
                        n = n + 1;
                    }
                }
            }
        }
        t = t + 1;
    }
    let c = tt_smh[i];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        let g = sm_g[c - 1];
        if g < SYM_CAP && tt_isl[g] == 4 {
            if sm_k[c - 1] == CT_K_S {
                tt_ls[g] = tt_ls[g] | sm_t[c - 1];
            } else {
                tt_lp[g] = tt_lp[g] | sm_t[c - 1];
            }
        } else {
            let q = tt_shq(g);
            if q < CT_SG {
                if sm_k[c - 1] == CT_K_S {
                    sg_shs[q] = sg_shs[q] | sm_t[c - 1];
                } else {
                    sg_shp[q] = sg_shp[q] | sm_t[c - 1];
                }
            }
        }
        c = sm_nx[c - 1];
        n = n + 1;
    }
    return 0;
}

// Scratch local g of the current function receives a secret under m
// (kind CT_K_S: its contents; CT_K_P: what it points to).
fn tt_sg_mark(g: u64, k: u64, m: u64) -> u64 {
    if m == 0 || g >= SYM_CAP {
        return 0;
    }
    let q = tt_shq(g);
    if tt_isl[g] != 4 && q < CT_SG {
        if k == CT_K_S {
            sg_shs[q] = sg_shs[q] | m;
        } else {
            sg_shp[q] = sg_shp[q] | m;
        }
    } else if k == CT_K_S {
        tt_ls[g] = tt_ls[g] | m;
    } else {
        tt_lp[g] = tt_lp[g] | m;
    }
    let f = tt_cur;
    if f >= MAX_FN {
        fail_at(1, 0);
    }
    let c = tt_smh[f];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        if sm_g[c - 1] == g && sm_k[c - 1] == k {
            if (sm_t[c - 1] | m) != sm_t[c - 1] {
                sm_t[c - 1] = sm_t[c - 1] | m;
                tt_chg = 1;
            }
            return 0;
        }
        c = sm_nx[c - 1];
        n = n + 1;
    }
    let j = tt_nsm;
    if j >= CT_CL {
        fail_at(1, 0);
    }
    sm_g[j] = g;
    sm_k[j] = k;
    sm_t[j] = m;
    sm_nx[j] = tt_smh[f];
    tt_smh[f] = j + 1;
    tt_nsm = j + 1;
    tt_chg = 1;
    return 0;
}

// Function f's effect: scratch global g holds a secret after it under m.
fn tt_mm_add(f: u64, g: u64, k: u64, m: u64) -> u64 {
    if m == 0 || f >= MAX_FN {
        return 0;
    }
    let c = tt_mmh[f];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        if mm_g[c - 1] == g && mm_k[c - 1] == k {
            if (mm_t[c - 1] | m) != mm_t[c - 1] {
                mm_t[c - 1] = mm_t[c - 1] | m;
                tt_chg = 1;
            }
            return 0;
        }
        c = mm_nx[c - 1];
        n = n + 1;
    }
    let j = tt_nmm;
    if j >= CT_CL {
        fail_at(1, 0);
    }
    mm_g[j] = g;
    mm_k[j] = k;
    mm_t[j] = m;
    mm_nx[j] = tt_mmh[f];
    tt_mmh[f] = j + 1;
    tt_nmm = j + 1;
    tt_chg = 1;
    return 0;
}

// At the end of function i's summary: its scratch locals' secrecy, less
// each one's own pseudo-parameter, is its effect for callers.
fn tt_sg_effects(i: u64) -> u64 {
    let k = 0;
    while k < tt_nlt && k < CT_LT fuel CT_LT {
        let s = tt_lt[k];
        if s >= SYM_CAP {
            fail_at(1, 0);
        }
        if tt_isl[s] == 4 {
            let own = 0;
            if tt_pk[s] < CT_NP {
                own = tt_bit(tt_pk[s], 0) | tt_bit(tt_pk[s], 1);
            }
            tt_mm_add(i, s, CT_K_S, (tt_ls[s] | own) ^ own);
            tt_mm_add(i, s, CT_K_P, (tt_lp[s] | own) ^ own);
        }
        k = k + 1;
    }
    let j = 0;
    while j < tt_nshl && j < CT_SG fuel CT_SG {
        let q = sg_shl[j];
        if q >= CT_SG {
            fail_at(1, 0);
        }
        let own = 0;
        if sg_shk[q] < CT_NP {
            own = tt_bit(sg_shk[q], 0) | tt_bit(sg_shk[q], 1);
        }
        tt_mm_add(i, sg_sym[q], CT_K_S, (sg_shs[q] | own) ^ own);
        tt_mm_add(i, sg_sym[q], CT_K_P, (sg_shp[q] | own) ^ own);
        j = j + 1;
    }
    return 0;
}

// The caller's view of scratch global g (a pseudo-argument).
fn tt_sg_view_s(g: u64) -> u64 {
    if g < SYM_CAP && tt_isl[g] == 4 {
        return tt_ls[g];
    }
    let q = tt_shq(g);
    if q < CT_SG {
        return sg_shs[q];
    }
    return CT_C;
}

fn tt_sg_view_p(g: u64) -> u64 {
    if g < SYM_CAP && tt_isl[g] == 4 {
        return tt_lp[g];
    }
    let q = tt_shq(g);
    if q < CT_SG {
        return sg_shp[q];
    }
    return CT_C;
}

// The pseudo-arguments of a call of g (after tt_args): the caller's view of
// each scratch global g opens, at g's pseudo-parameter positions.
fn tt_vargs(g: u64) -> u64 {
    if tt_nsg == 0 || g >= MAX_FN {
        return 0;
    }
    let np = tt_npf[g];
    let j = 0;
    let w = 0;
    while w < CT_SGW fuel CT_SGW {
        let v = tt_op[tt_sgw(g, w)];
        let b = 0;
        while v != 0 && b < 64 fuel 64 {
            if ((v >> b) & 1) == 1 {
                v = v ^ (1 << b);
                let q = w * 64 + b;
                let k = wadd(np, j);
                j = wadd(j, 1);
                if k < CT_NP2 && q < tt_nsg {
                    let s = sg_sym[q];
                    tt_as[k] = tt_sg_view_s(s);
                    tt_ap[k] = tt_sg_view_p(s);
                    tt_aa[k] = 0;
                    tt_ab[k] = 0;
                    tt_vg[k] = s + 1;
                    if tt_na < k + 1 {
                        tt_na = k + 1;
                    }
                }
            }
            b = b + 1;
        }
        w = w + 1;
    }
    return 0;
}

// ev's share of a call of g (summary sets gs, gp) from its
// pseudo-arguments, into ev_vs and ev_vp.
fn tt_ev_vargs(g: u64, gs: u64, gp: u64) -> u64 {
    ev_vs = 0;
    ev_vp = 0;
    if tt_nsg == 0 || g >= MAX_FN {
        return 0;
    }
    let np = tt_npf[g];
    let j = 0;
    let w = 0;
    while w < CT_SGW fuel CT_SGW {
        let v = tt_op[tt_sgw(g, w)];
        let b = 0;
        while v != 0 && b < 64 fuel 64 {
            if ((v >> b) & 1) == 1 {
                v = v ^ (1 << b);
                let q = w * 64 + b;
                let k = wadd(np, j);
                j = wadd(j, 1);
                if k < CT_NP && q < tt_nsg {
                    let s = sg_sym[q];
                    let as = tt_sg_view_s(s);
                    let ap = tt_sg_view_p(s);
                    if ((gs >> (2 * k)) & 1) == 1 {
                        ev_vs = ev_vs | as;
                    }
                    if ((gs >> (2 * k + 1)) & 1) == 1 {
                        ev_vs = ev_vs | ap;
                    }
                    if ((gp >> (2 * k)) & 1) == 1 {
                        ev_vp = ev_vp | as;
                    }
                    if ((gp >> (2 * k + 1)) & 1) == 1 {
                        ev_vp = ev_vp | ap;
                    }
                }
            }
            b = b + 1;
        }
        w = w + 1;
    }
    return 0;
}

// A call's effects on scratch globals: g's, in the caller's terms.
fn tt_sg_calleff(g: u64) -> u64 {
    let c = tt_mmh[g];
    let n = 0;
    while c != 0 && n < CT_CL fuel CT_CL {
        if c > CT_CL {
            fail_at(1, 0);
        }
        let m = tt_subst(mm_t[c - 1]);
        let s = mm_g[c - 1];
        if m != 0 && s < SYM_CAP {
            if tt_isl[s] == 4 || tt_shq(s) < CT_SG {
                tt_sg_mark(s, mm_k[c - 1], m);
            } else {
                cx_put_sym(s);
                put(' ');
                cx_put_sym(sf_fs(tt_cur));
                put(' ');
                cx_put_sym(sf_fs(g));
                put('\n');
                flush();
                fail_at(77, s);
            }
        }
        c = mm_nx[c - 1];
        n = n + 1;
    }
    return 0;
}

// The position of parameter s of function i, or 64.
fn tt_param_pos(i: u64, s: u64) -> u64 {
    let lp = sf_ft(i);
    if lp >= MAX_TOK - 1 {
        return 64;
    }
    let rp = sf_match(lp);
    let t = lp + 1;
    let pk = 0;
    while t < rp && t < MAX_TOK - 1 && pk < 64 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_COLON) {
            if sf_ts(t) == s {
                return pk;
            }
            pk = pk + 1;
        }
        t = t + 1;
    }
    return 64;
}

// Function i's parameter count.
fn tt_count_params(i: u64) -> u64 {
    let lp = sf_ft(i);
    if lp >= MAX_TOK - 1 {
        fail_at(1, 0);
    }
    let rp = sf_match(lp);
    let t = lp + 1;
    let pk = 0;
    while t < rp && t < MAX_TOK - 1 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_COLON) {
            pk = wadd(pk, 1);
        }
        t = t + 1;
    }
    return pk;
}

// ---- the rules ----

fn tt_viol(t: u64, r: u64) -> u64 {
    if tt_trust_end != 0 && t < tt_trust_end {
        // an escape counts once per statement it covers
        if tt_trust_cnt != tt_trust_end {
            tt_trust_cnt = tt_trust_end;
            if tt_cur < MAX_FN && tt_insc[tt_cur] != 0 {
                tt_ntrust = tt_inc(tt_ntrust);
            }
        }
        return 0;
    }
    if tt_cur >= MAX_FN || tt_insc[tt_cur] == 0 {
        return 0;
    }
    tt_nv = tt_inc(tt_nv);
    let i = tt_cur;
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    tt_fv[i] = tt_inc(tt_fv[i]);
    let k = 0;
    while k < 9 fuel 9 {
        put(tt_m_head[k]);
        k = k + 1;
    }
    cx_put_sym(sf_fs(i));
    put(' ');
    tt_put_where(t);
    put(':');
    put(' ');
    // rule word r of tt_m_rule
    let w = 0;
    let j = 0;
    while j < 63 && w < r fuel 64 {
        if tt_m_rule[j] == ' ' {
            w = w + 1;
        }
        j = j + 1;
    }
    while j < 63 && tt_m_rule[j] != ' ' fuel 64 {
        put(tt_m_rule[j]);
        j = j + 1;
    }
    put('\n');
    return 0;
}

fn tt_sec(m: u64) -> u64 {
    return (m & tt_sig) != 0;
}

// Is token t an operator that binds looser than * / % (an operand of / or
// % ends there)?
fn tt_loose(t: u64) -> u64 {
    if sf_tk(t) != TK_P {
        return 0;
    }
    let v = sf_tv(t);
    return v != P_STAR && v != P_SLASH && v != P_PCT && v != P_DOT && v != P_BANG;
}

// Is token p where an operand stops going left (an opener, a separator, a
// keyword)?
fn tt_lstop(p: u64) -> u64 {
    if tt_isp(p, P_LP) || tt_isp(p, P_LS) || tt_isp(p, P_COMMA) || tt_isp(p, P_SEMI) || tt_isp(p, P_LB) || tt_isp(p, P_RB) || tt_isp(p, P_EQ) {
        return 1;
    }
    return sf_tk(p) == TK_IDENT && sf_tv(p) <= S_CONTINUE;
}

// The opener matching the closer at p, scanning back no further than lo.
fn tt_back(p: u64, lo: u64) -> u64 {
    let d = 0;
    let q = p;
    let st = 0;
    while q > lo && q < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(q, P_RP) || tt_isp(q, P_RS) {
            d = wadd(d, 1);
        } else if tt_isp(q, P_LP) || tt_isp(q, P_LS) {
            if d <= 1 {
                return q;
            }
            d = d - 1;
        }
        q = q - 1;
    }
    return lo;
}

// The operands left and right of the operator at t (to a looser operator,
// or to && and || when logic is set): secret when either is.
fn tt_opnd_sec(t: u64, lo: u64, hi: u64, logic: u64) -> u64 {
    let a = t;
    let n = 0;
    while a > lo && n < MAX_TOK fuel MAX_TOK {
        let p = a - 1;
        if tt_isp(p, P_RP) || tt_isp(p, P_RS) {
            a = tt_back(p, lo);
            // a call or index: its name too
            if a > lo && tt_id(a - 1) {
                a = a - 1;
            }
        } else if tt_lstop(p) {
            break;
        } else if logic {
            if tt_isp(p, P_ANDAND) || tt_isp(p, P_OROR) {
                break;
            }
            a = p;
        } else if tt_loose(p) {
            break;
        } else {
            a = p;
        }
        n = n + 1;
    }
    let b = wadd(t, 1);
    n = 0;
    while b < hi && b < MAX_TOK && n < MAX_TOK fuel MAX_TOK {
        if tt_isp(b, P_LP) || tt_isp(b, P_LS) {
            b = wadd(sf_match(b), 1);
        } else if tt_isp(b, P_RP) || tt_isp(b, P_RS) || tt_isp(b, P_COMMA) || tt_isp(b, P_SEMI) || tt_isp(b, P_LB) || sf_iskw(b, S_FUEL) {
            break;
        } else if logic {
            if tt_isp(b, P_ANDAND) || tt_isp(b, P_OROR) {
                break;
            }
            b = b + 1;
        } else if tt_loose(b) {
            break;
        } else {
            b = b + 1;
        }
        n = n + 1;
    }
    ev(a, t);
    let l = tt_sec(ev_s);
    ev(wadd(t, 1), b);
    return l || tt_sec(ev_s);
}

// The '{' of the if or while condition from t.
fn tt_cond_lb(t: u64) -> u64 {
    let i = t;
    let st = 0;
    while i < tt_b1 && i < MAX_TOK && st < MAX_TOK fuel MAX_TOK {
        st = st + 1;
        if tt_isp(i, P_LB) {
            return i;
        }
        if tt_isp(i, P_LP) || tt_isp(i, P_LS) {
            i = wadd(sf_match(i), 1);
        } else {
            i = i + 1;
        }
    }
    return tt_b1;
}

// Is the block at lb (an if's then block) a halting guard: its first
// statement exits or calls a function that never returns (cost.tl's
// ic_noret), and no else follows?
fn tt_guard(lb: u64) -> u64 {
    if lb >= MAX_TOK - 2 || !tt_isp(lb, P_LB) {
        return 0;
    }
    let e = sf_match(lb);
    if e >= MAX_TOK - 1 || sf_iskw(e + 1, S_ELSE) {
        return 0;
    }
    let t = lb + 1;
    if !tt_id(t) || !tt_isp(t + 1, P_LP) {
        return 0;
    }
    let s = sf_ts(t);
    if s == S_EXIT {
        return 1;
    }
    if !tt_is_fn(s) {
        return 0;
    }
    return ic_noret(s);
}

// Any of the call's arguments (tt_args) secret (S, or P when p is set).
fn tt_any_arg(p: u64) -> u64 {
    let k = 0;
    while k < tt_na && k < CT_NP2 fuel CT_NP2 {
        if tt_sec(tt_as[k]) || (p && tt_sec(tt_ap[k])) {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// The rules at token t of the function being checked.
fn tt_rule_at(t: u64) -> u64 {
    if t >= MAX_TOK - 2 {
        fail_at(1, 0);
    }
    if sf_iskw(t, S_IF) {
        let c = tt_cond_lb(t + 1);
        ev(t + 1, c);
        if tt_sec(ev_s) && tt_stmt_start(t) && tt_stmt_ann(t, CT_LN_DECL) {
            // a published verdict (counted at the statement)
            tt_cond_end = c;
            return 0;
        }
        if tt_sec(ev_s) {
            if tt_guard(c) {
                // a halting guard: like tl0's own checks, never taken
                // while the program runs
                tt_nguard = tt_inc(tt_nguard);
            } else {
                tt_viol(t, CT_R_BRANCH);
            }
        }
        tt_cond_end = c;
    } else if sf_iskw(t, S_WHILE) {
        let c = tt_cond_lb(t + 1);
        ev(t + 1, c);
        if tt_sec(ev_s) {
            tt_viol(t, CT_R_LOOP);
        }
        tt_cond_end = c;
    } else if (tt_isp(t, P_ANDAND) || tt_isp(t, P_OROR)) && t >= tt_cond_end {
        if tt_opnd_sec(t, tt_b0, tt_b1, 1) {
            tt_viol(t, CT_R_BRANCH);
        }
    } else if tt_isp(t, P_SLASH) || tt_isp(t, P_PCT) {
        if tt_opnd_sec(t, tt_b0, tt_b1, 0) {
            tt_viol(t, CT_R_DIV);
        }
    } else if tt_isp(t, P_LS) && t > tt_b0 && tt_id(t - 1) {
        let c = sf_match(t);
        ev(t + 1, c);
        if tt_sec(ev_s) {
            tt_viol(t, CT_R_INDEX);
        }
    } else if tt_id(t) && tt_isp(t + 1, P_LP) && tt_local(sf_ts(t)) == 0 {
        let s = sf_ts(t);
        if s == S_LOAD64 || s == S_LOAD8 || s == S_STORE64 || s == S_STORE8 || s == S_PREFETCH {
            tt_args(t + 1);
            if tt_na >= 1 && tt_sec(tt_as[0]) {
                tt_viol(t, CT_R_ADDR);
            }
        } else if s == S_VCOPY || s == S_VZERO || s == S_VEQ || s == S_VISZERO {
            tt_args(t + 1);
            if tt_any_arg(0) {
                tt_viol(t, CT_R_ADDR);
            }
        } else if s == S_CALL2 {
            tt_args(t + 1);
            if tt_any_arg(1) {
                tt_viol(t, CT_R_CALL);
            }
        } else if s == S_SYSCALL6 {
            tt_args(t + 1);
            if tt_any_arg(0) {
                tt_viol(t, CT_R_CALL);
            }
        } else if tt_is_fn(s) {
            let g = sf_fn_of(s);
            let pm = tt_pubm[g];
            if pm != 0 {
                tt_args(t + 1);
                let k = 0;
                while k < tt_na && k < CT_NP fuel CT_NP {
                    if ((pm >> k) & 1) == 1 && tt_sec(tt_as[k]) {
                        tt_viol(tt_aa[k], CT_R_PUBARG);
                    }
                    k = k + 1;
                }
            }
        }
    }
    return 0;
}

// Check function i under its context.
fn tt_check(i: u64) -> u64 {
    tt_begin(i);
    tt_locals();
    tt_sig = tt_cx[i];
    let tnt = (tt_sig & (CT_C - 1)) != 0;
    tt_trust_end = 0;
    tt_cond_end = 0;
    // "// ct-trusted: why" above the fn: none of its statements is checked
    let ftr = tt_fn_ann(i, CT_LN_TRUST);
    if ftr {
        tt_trust_end = tt_b1;
    }
    let t = tt_b0;
    while t < tt_b1 && t < MAX_TOK - 2 fuel MAX_TOK {
        if tt_stmt_start(t) && !tt_isp(t, P_RB) && !tt_isp(t, P_LB) {
            let e = tt_stmt_end(t, tt_b1);
            ev(t, e);
            let sec = tt_sec(ev_s | ev_p);
            if sec {
                tnt = 1;
            }
            if tt_stmt_ann(t, CT_LN_TRUST) && ftr == 0 {
                tt_trust_end = e;
            }
            if tt_stmt_ann(t, CT_LN_DECL) && sec && tt_insc[i] != 0 {
                tt_ndecl = tt_inc(tt_ndecl);
            }
        }
        tt_rule_at(t);
        t = t + 1;
    }
    tt_trust_end = 0;
    if i >= MAX_FN {
        fail_at(1, 0);
    }
    tt_tnt[i] = tnt;
    let bf = 1;
    t = tt_b0;
    while t < tt_b1 && t < MAX_TOK fuel MAX_TOK {
        if sf_iskw(t, S_IF) || sf_iskw(t, S_ELSE) || sf_iskw(t, S_BREAK) || sf_iskw(t, S_CONTINUE) || tt_isp(t, P_ANDAND) || tt_isp(t, P_OROR) {
            bf = 0;
        }
        t = t + 1;
    }
    tt_brf[i] = bf;
    return 0;
}

@total fn tt_brfree_of(i: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    return tt_brf[i];
}

// ---- the pass ----

// Does function i's "// ct-secret:" line name return?
fn tt_sec_ret(i: u64) -> u64 {
    let ft = sf_ft(i);
    if ft < 2 || ft >= MAX_TOK - 1 {
        return 0;
    }
    let a = tt_ann_above(sf_tl(ft - 2), CT_LN_SEC);
    if a == 0 {
        return 0;
    }
    return tt_names(a, S_RETURN);
}

// Mask of function i's parameters named by its annotation of kind k.
fn tt_pmask(i: u64, k: u64) -> u64 {
    let ft = sf_ft(i);
    if ft < 2 || ft >= MAX_TOK - 1 {
        return 0;
    }
    let a = tt_ann_above(sf_tl(ft - 2), k);
    if a == 0 {
        return 0;
    }
    let rp = sf_match(ft);
    let t = ft + 1;
    let pk = 0;
    let m = 0;
    while t < rp && t < MAX_TOK - 1 fuel MAX_TOK {
        if tt_id(t) && tt_isp(t + 1, P_COLON) {
            if pk < 64 && tt_names(a, sf_ts(t)) {
                m = m | (1 << pk);
            }
            pk = wadd(pk, 1);
        }
        t = t + 1;
    }
    return m;
}

// The whole pass: sources, summaries, contexts, rules. Returns the
// violations.
fn tt_run() -> u64 {
    tt_lines();
    // cost.tl's facts: which functions never return
    ic_prep();
    let n = n_fl;
    if n > MAX_FN {
        fail_at(1, 0);
    }
    let i = 0;
    while i < n fuel MAX_FN {
        tt_pubm[i] = tt_pmask(i, CT_LN_PUB);
        tt_secm[i] = tt_pmask(i, CT_LN_SEC);
        tt_secr[i] = tt_sec_ret(i);
        tt_poutm[i] = tt_pmask(i, CT_LN_POUT);
        if tt_secm[i] != 0 || tt_secr[i] != 0 {
            tt_nsrc = tt_inc(tt_nsrc);
        }
        tt_cx[i] = CT_C;
        tt_insc[i] = tt_scope(i);
        tt_pfn[i] = tt_fn_ann(i, CT_LN_PFN);
        tt_pub[i] = tt_pfn[i];
        i = i + 1;
    }
    // declared secret globals and field consts
    let t = 0;
    while t < t0_n_tok && t < MAX_TOK - 1 fuel MAX_TOK {
        if (sf_iskw(t, S_VAR) || sf_iskw(t, S_CONST)) && tt_id(t + 1) {
            let l = sf_tl(t);
            if tt_decl_ann(l, CT_LN_SEC) {
                let s = sf_ts(t + 1);
                if sf_iskw(t, S_VAR) {
                    tt_gs[s] = 1;
                } else {
                    tt_gp[s] = 1;
                }
                tt_nsrc = tt_inc(tt_nsrc);
            }
            if sf_iskw(t, S_CONST) && tt_has_slots(t) {
                tt_slotc[sf_ts(t + 1)] = 1;
            }
            // ("// ct-public" or "// ct-public: why": before a var or
            // const both mean public metadata)
            if tt_decl_ann(l, CT_LN_PUBG) || tt_decl_ann(l, CT_LN_PUB) {
                tt_gpub[sf_ts(t + 1)] = 1;
                tt_ngpub = tt_inc(tt_ngpub);
            }
        }
        t = t + 1;
    }
    tt_privs(n);
    tt_region(n);
    tt_scratch(n);
    // summaries
    let r = 0;
    tt_chg = 1;
    while tt_chg && r < CT_ROUNDS fuel CT_ROUNDS {
        tt_chg = 0;
        r = r + 1;
        i = 0;
        while i < n fuel MAX_FN {
            tt_sum(i);
            i = i + 1;
        }
    }
    tt_nround = r;
    // contexts
    let grew = 1;
    r = 0;
    while grew && r < CT_ROUNDS fuel CT_ROUNDS {
        grew = 0;
        r = r + 1;
        i = 0;
        while i < n fuel MAX_FN {
            if tt_ctx(i) {
                grew = 1;
            }
            i = i + 1;
        }
    }
    // rules
    i = 0;
    while i < n fuel MAX_FN {
        if tt_pfn[i] != 0 && tt_insc[i] != 0 {
            tt_begin(i);
            // (its parameters: the scratch state it opens is what the
            // escape covers)
            if (tt_cx[i] & tt_ones(wmul(2, tt_npf[i])) & (CT_C - 1)) != 0 {
                tt_viol(sf_ft(i), CT_R_PUBFN);
            }
            tt_npfn = tt_inc(tt_npfn);
        }
        let harn = tt_insc[i] == 0;
        if tt_pub[i] != 0 && tt_insc[i] != 0 {
            tt_npub = tt_inc(tt_npub);
            tt_insc[i] = 0;
        }
        tt_check(i);
        if tt_tnt[i] != 0 && tt_insc[i] == 0 {
            if harn {
                tt_nharn = tt_inc(tt_nharn);
            }
            tt_tnt[i] = 0;
        }
        if tt_tnt[i] != 0 {
            tt_ntnt = tt_inc(tt_ntnt);
            if tt_poutm[i] != 0 {
                tt_ndecl = tt_inc(tt_ndecl);
            }
            if cx_is_ct(sf_fs(i)) {
                tt_nct = tt_inc(tt_nct);
            }
            if tt_fv[i] == 0 {
                tt_nok = tt_inc(tt_nok);
            }
        }
        i = i + 1;
    }
    return tt_nv;
}

// Function i handles a secret.
@total fn tt_tainted(i: u64) -> u64 {
    if i >= MAX_FN {
        return 0;
    }
    return tt_tnt[i];
}

var tt_m_g: [u8; 32] = "cttaint secret memory: ";
var tt_m_by: [u8; 32] = " marked by ";

var tt_m_sg: [u8; 32] = "cttaint secret scratch: ";
var tt_m_af: [u8; 32] = " after ";

// ctx86 -v: every scratch global a function leaves secret (in any
// context), and the function.
var tt_m_sgl: [u8; 32] = "cttaint scratch global: ";

fn tt_list_scratch() -> u64 {
    let q = 0;
    while q < tt_nsg && q < CT_SG fuel CT_SG {
        let g = sg_sym[q];
        cx_puts(tt_m_sgl, 32);
        cx_put_sym(g);
        if g < SYM_CAP && tt_sgid[g] == 0 {
            put(' ');
            put('d');
        }
        put('\n');
        q = q + 1;
    }
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let c = tt_mmh[i];
        let n = 0;
        while c != 0 && n < CT_CL fuel CT_CL {
            if c > CT_CL {
                fail_at(1, 0);
            }
            if (mm_t[c - 1] & CT_C) != 0 {
                cx_puts(tt_m_sg, 32);
                cx_put_sym(mm_g[c - 1]);
                if mm_k[c - 1] == CT_K_P {
                    put('*');
                }
                cx_puts(tt_m_af, 32);
                cx_put_sym(sf_fs(i));
                put('\n');
            }
            c = mm_nx[c - 1];
            n = n + 1;
        }
        i = i + 1;
    }
    return 0;
}

var tt_dbg: [u8; 128];
var tt_m_dl: [u8; 32] = "cttaint scratch view: ";


// ctx86 LIST -v FN: function FN's scratch locals and their S and P sets in
// its summary.
fn tt_dump_fn() -> u64 {
    let n = tt_argvk(3);
    if n == 0 || n > 120 {
        return 0;
    }
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let s = sf_fs(i);
        if sym_len[s] == n {
            let a = sym_start[s];
            let k = 0;
            let same = 1;
            while k < n && k < 128 fuel 128 {
                let x = wadd(a, k);
                if x >= POOL_CAP {
                    same = 0;
                } else if sym_pool[x] != tt_dbg[k] {
                    same = 0;
                }
                k = k + 1;
            }
            if same {
                tt_begin(i);
                tt_locals();
                put_num(tt_cx[i]);
                put('\n');
                let j = 0;
                while j < tt_nlt && j < CT_LT fuel CT_LT {
                    let g = tt_lt[j];
                    cx_puts(tt_m_dl, 32);
                    cx_put_sym(g);
                    put(' ');
                    put_num(tt_isl[g]);
                    put(' ');
                    put_num(tt_ls[g]);
                    put(' ');
                    put_num(tt_lp[g]);
                    put('\n');
                    j = j + 1;
                }
            }
        }
        i = i + 1;
    }
    return 0;
}

// ctx86 -v: every global and field const that holds a secret, and the
// function whose store made it so.
fn tt_list_globals() -> u64 {
    tt_list_scratch();
    if argc() > 3 {
        tt_dump_fn();
    }
    let s = 0;
    while s < SYM_CAP fuel SYM_CAP {
        if tt_gs[s] != 0 || tt_gp[s] != 0 {
            cx_puts(tt_m_g, 32);
            cx_put_sym(s);
            let w = tt_gwhy[s];
            if w != 0 && w <= MAX_FN {
                cx_puts(tt_m_by, 32);
                cx_put_sym(sf_fs(w - 1));
                put(' ');
                tt_put_where(tt_gwt[s]);
            }
            put('\n');
        }
        s = s + 1;
    }
    return 0;
}
@halts("the constant-time checker: a bad program or a full table stops it with its error code");
@kinds("outside the node: compares its CT_, P_, S_, TK_, TYK_ kinds as numbers");
