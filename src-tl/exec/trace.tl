// tl-exec trace.tl: the call frames, logs and touched state of one
// transaction, recorded for the node's debug_trace* methods
// (node/rpc_trace.tl). While tr_on is 0 every hook costs one flag test at a
// frame boundary, a log or a transaction's end; evm.tl's dispatch loop runs
// no tracer code.
//
// Frames are kept in call order, a parent before its children (revm's call
// trace arena order): evm.tl's ev_call / ev_create / ev_selfdestruct, the
// transaction's top-level call in tx.tl and each call of a 0x76 batch in
// the node's handler.tl call tr_enter before the frame runs and tr_exit
// after it (precompile calls and calls into code-less accounts included).
// A frame that halts exceptionally names its reason (tr_halt, from
// ev_exec_frame, or tr_fail). Logs (logs.tl lg_put inside a transaction)
// are attached to the open frame with their position among its children
// and their index among the transaction's logs.
//
// State: the tracer drops tl-exec's state cache before a traced
// transaction (rpc_trace.tl), so every account and slot in state.tl at its
// end was loaded by it, as revm's per-transaction state is. tr_state_pre
// (sx_tx_end, before deletes) records each account's pre-transaction
// balance, nonce and code (the journal's first old value, else the current
// one) and each slot's original value; tr_state_post (after sx_tx_end)
// the values the transaction leaves.

const TR_MAXF = 262144;
const TR_FS = 296;           // frame record bytes
const TRF_PARENT = 0;        // parent frame + 1, 0 for a root
const TRF_KIND = 8;          // TRK_*
const TRF_DEPTH = 16;
const TRF_GAS = 24;          // gas the frame was given
const TRF_LEFT = 32;         // gas it returned
const TRF_IN = 40;           // heap offset, length
const TRF_INN = 48;
const TRF_OUT = 56;
const TRF_OUTN = 64;
const TRF_ST = 72;           // EV_OK / EV_REVERT / EV_ERR (EV_CONT while open)
const TRF_HALT = 80;         // TRH_* of a frame that did not succeed
const TRF_NCH = 88;          // children so far
const TRF_FIRST = 96;        // first child + 1
const TRF_NEXT = 104;        // next sibling + 1
const TRF_LAST = 112;        // last child + 1
const TRF_LOG0 = 120;        // first log + 1
const TRF_LOGL = 128;        // last log + 1
const TRF_FROM = 136;        // 20 bytes
const TRF_TO = 160;          // 20 bytes
const TRF_VAL = 184;         // 32 bytes big-endian
const TRF_ID = 216;          // the frame's index
const TRF_PRE = 224;         // 1 when the callee is a precompile
const TRF_SD = 232;          // 1: the frame self-destructed
const TRF_SDTO = 240;        // its beneficiary (20 bytes)
const TRF_SDVAL = 264;       // the balance it sent (32 bytes)

const TRK_CALL = 0;
const TRK_STATIC = 1;
const TRK_DELEGATE = 2;
const TRK_CALLCODE = 3;
const TRK_CREATE = 4;
const TRK_CREATE2 = 5;
const TRK_SELFDESTRUCT = 6;

const TRH_NONE = 0;
const TRH_REVERT = 1;
const TRH_OOG = 2;
const TRH_NOTFOUND = 3;
const TRH_FE = 4;
const TRH_UNDER = 5;
const TRH_OVER = 6;
const TRH_JUMP = 7;
const TRH_STATIC = 8;
const TRH_CSIZE = 9;
const TRH_CEF = 10;
const TRH_COLLISION = 11;
const TRH_DEPTH = 12;
const TRH_FUNDS = 13;
const TRH_OOB = 14;
const TRH_NONCE = 15;

const TR_HEAP = 268435456;
const TR_MAXL = 262144;
const TR_LS = 64;            // log record: frame, position, index, next + 1, heap offset, ntop, dlen
const TR_MAXA = 65536;
const TR_AS = 160;           // account: addr 32 | pre bal 32 | post bal 32 | pre nonce @96 | post nonce @104 | pre code @112, len @120 | post code @128, len @136 | post flags @144 | pre live @152
const TR_MAXS = 524288;
const TR_SS = 104;           // slot: account index | key 32 @8 | pre 32 @40 | post 32 @72

var tr_on: u64;
var tr_ready: u64;
var tr_f: u64;
var tr_nf: u64;
var tr_cur: u64;             // open frame + 1
var tr_heap: u64;
var tr_hp: u64;
var tr_l: u64;
var tr_nl: u64;
var tr_over: u64;            // a table filled up: the trace is incomplete
var tr_tw: u64;              // scratch
var tr_a: u64;               // account records
var tr_na: u64;
var tr_s: u64;               // slot records
var tr_ns: u64;
var tr_post: u64;            // tr_state_post ran
var tr_logk: u64;            // logs seen this transaction
var tr_batch: u64;           // 1: frame 0 is the root a 0x76 batch's calls run under (handler.tl)

fn tr_init() -> u64 {
    if tr_ready == 1 {
        return 0;
    }
    tr_ready = 1;
    tr_f = rt_mmap(TR_FS * TR_MAXF);
    tr_heap = rt_mmap(TR_HEAP);
    tr_l = rt_mmap(TR_LS * TR_MAXL);
    tr_a = rt_mmap(TR_AS * TR_MAXA);
    tr_s = rt_mmap(TR_SS * TR_MAXS);
    tr_tw = rt_mmap(4096);
    return 0;
}

// Starts recording one transaction.
fn tr_begin() -> u64 {
    tr_init();
    tr_nf = 0;
    tr_cur = 0;
    tr_hp = 0;
    tr_nl = 0;
    tr_over = 0;
    tr_na = 0;
    tr_ns = 0;
    tr_post = 0;
    tr_logk = 0;
    tr_batch = 0;
    return 0;
}

fn tr_fr(f: u64) -> u64 {
    return tr_f + TR_FS * f;
}

// n bytes at p onto the heap: their offset.
fn tr_bytes(p: u64, n: u64) -> u64 {
    let o = tr_hp;
    if n == 0 {
        return o;
    }
    if tr_hp + n + 8 > TR_HEAP {
        tr_over = 1;
        return 0;
    }
    ev_move(tr_heap + o, p, n);
    tr_hp = tr_hp + (n + 7) / 8 * 8;
    return o;
}

// The 20-byte address of word w at d.
fn tr_addr(d: u64, w: u64) -> u64 {
    w_to_be(tr_tw, 0, w);
    ev_move(d, tr_tw + 12, 20);
    return 0;
}

// Opens a frame of kind from account word from_w to account word to_w
// carrying value word value_w (0: none), input n bytes at inp, gas.
fn tr_enter(kind: u64, from_w: u64, to_w: u64, value_w: u64, inp: u64, n: u64, gas: u64) -> u64 {
    if tr_nf == TR_MAXF {
        rt_fatal(91);
    }
    let f = tr_nf;
    tr_nf = tr_nf + 1;
    let r = tr_fr(f);
    let k = 0;
    while k < TR_FS fuel TR_FS {
        store64(r + k, 0);
        k = k + 8;
    }
    store64(r + TRF_PARENT, tr_cur);
    store64(r + TRF_KIND, kind);
    store64(r + TRF_GAS, gas);
    store64(r + TRF_ST, EV_CONT);
    store64(r + TRF_ID, f);
    store64(r + TRF_IN, tr_bytes(inp, n));
    store64(r + TRF_INN, n);
    tr_addr(r + TRF_FROM, from_w);
    tr_addr(r + TRF_TO, to_w);
    if value_w != 0 {
        w_to_be(r + TRF_VAL, 0, value_w);
    }
    if tr_cur != 0 {
        let p = tr_fr(tr_cur - 1);
        store64(r + TRF_DEPTH, load64(p + TRF_DEPTH) + 1);
        store64(p + TRF_NCH, load64(p + TRF_NCH) + 1);
        if load64(p + TRF_LAST) == 0 {
            store64(p + TRF_FIRST, f + 1);
        } else {
            store64(tr_fr(load64(p + TRF_LAST) - 1) + TRF_NEXT, f + 1);
        }
        store64(p + TRF_LAST, f + 1);
    }
    tr_cur = f + 1;
    return 0;
}

// Closes the open frame: status st, gas left, output.
fn tr_exit(st: u64, left: u64, out: u64, outn: u64) -> u64 {
    if tr_cur == 0 {
        return 0;
    }
    let r = tr_fr(tr_cur - 1);
    store64(r + TRF_ST, st);
    store64(r + TRF_LEFT, left);
    store64(r + TRF_OUT, tr_bytes(out, outn));
    store64(r + TRF_OUTN, outn);
    if st == EV_REVERT {
        store64(r + TRF_HALT, TRH_REVERT);
    } else if st == EV_ERR && load64(r + TRF_HALT) == TRH_NONE {
        store64(r + TRF_HALT, TRH_OOG);
    }
    tr_cur = load64(r + TRF_PARENT);
    return 0;
}

// The open frame's halt reason (set before tr_exit; the first one stays).
fn tr_fail(h: u64) -> u64 {
    if tr_cur == 0 {
        return 0;
    }
    let r = tr_fr(tr_cur - 1);
    if load64(r + TRF_HALT) == TRH_NONE {
        store64(r + TRF_HALT, h);
    }
    return 0;
}

// SELFDESTRUCT in the open frame to account word to_w with value word v
// (revm's selfdestruct inspector: fields of the frame, not a frame).
fn tr_selfdestruct(to_w: u64, v: u64) -> u64 {
    if tr_cur == 0 {
        return 0;
    }
    let r = tr_fr(tr_cur - 1);
    store64(r + TRF_SD, 1);
    tr_addr(r + TRF_SDTO, to_w);
    w_to_be(r + TRF_SDVAL, 0, v);
    return 0;
}

// The open frame calls a precompile.
fn tr_mark_pre() -> u64 {
    if tr_cur != 0 {
        store64(tr_fr(tr_cur - 1) + TRF_PRE, 1);
    }
    return 0;
}

// Why a frame stopped with EV_ERR at op with gas left and stack height sp
// (evm.tl ev_exec_frame, before it restores the caller): the reasons revm
// names, from the same checks ev_run makes.
fn tr_halt(op: u64, gas: u64, sp: u64, stat: u64, stk: u64, rdlen: u64) -> u64 {
    let h = TRH_OOG;
    let t = ev_tab[op];
    if op == 0xfe {
        h = TRH_FE;
    } else if op_valid[op] == 0 || t >= EV_TBAD {
        h = TRH_NOTFOUND;
    } else if gas < (t & EV_M32) {
        h = TRH_OOG;
    } else if sp < ((t >> 32) & 255) {
        h = TRH_UNDER;
    } else if sp > (t >> 40) {
        h = TRH_OVER;
    } else if op == 0x56 || op == 0x57 {
        h = TRH_JUMP;
    } else if stat == 1 && (op == 0x55 || op == 0x5d || (op >= 0xa0 && op <= 0xa4) || op == 0xf0 || op == 0xf5 || op == 0xff) {
        h = TRH_STATIC;
    } else if stat == 1 && op == 0xf1 && w_is_zero(stk + 32 * (sp - 3)) == 0 {
        h = TRH_STATIC;
    } else if op == 0x3e {
        // RETURNDATACOPY past the return data
        let o = stk + 32 * (sp - 2);
        let s = stk + 32 * (sp - 3);
        if w_fits64(o) == 0 || w_fits64(s) == 0 || w_low64(s) > rdlen || w_low64(o) > rdlen - w_low64(s) {
            h = TRH_OOB;
        }
    }
    return tr_fail(h);
}

// A log the open frame emitted (logs.tl lg_put): k is its index among the
// transaction's logs so far; the record at rec (logs.tl layout) is copied.
fn tr_log(k0: u64, rec: u64) -> u64 {
    let k = tr_logk;                 // revm's inspector counts every log it sees, kept or reverted
    tr_logk = tr_logk + 1;
    if tr_nl == TR_MAXL {
        tr_over = 1;
        return 0;
    }
    if tr_cur == 0 {
        return 0;
    }
    let ntop = load64(rec + 8);
    let n = load64(rec + 16);
    let l = tr_l + TR_LS * tr_nl;
    let f = tr_cur - 1;
    let r = tr_fr(f);
    store64(l, f);
    store64(l + 8, load64(r + TRF_NCH));
    store64(l + 16, k);
    store64(l + 24, 0);
    store64(l + 32, tr_bytes(rec + 24, 20 + 32 * ntop + n));
    store64(l + 40, ntop);
    store64(l + 48, n);
    if load64(r + TRF_LOGL) == 0 {
        store64(r + TRF_LOG0, tr_nl + 1);
    } else {
        store64(tr_l + TR_LS * (load64(r + TRF_LOGL) - 1) + 24, tr_nl + 1);
    }
    store64(r + TRF_LOGL, tr_nl + 1);
    tr_nl = tr_nl + 1;
    return 0;
}

// ---- touched state ---------------------------------------------------------

fn tr_acct(j: u64) -> u64 {
    return tr_a + TR_AS * j;
}

fn tr_slot(j: u64) -> u64 {
    return tr_s + TR_SS * j;
}

// sx_tx_end, before its deletes: every account and slot the transaction
// loaded (record j is state.tl's account / entry j), with its
// pre-transaction values.
fn tr_state_pre() -> u64 {
    tr_na = 0;
    tr_ns = 0;
    let i = 0;
    while i < sx_n fuel SX_MAXA {
        let r = tr_acct(i);
        sx_wcopy(r, sx_addr + 32 * i);
        sx_wcopy(r + 32, sx_bal + 32 * i);
        store64(r + 96, sx_nonce[i]);
        store64(r + 112, sx_code[i]);
        store64(r + 120, sx_clen[i]);
        store64(r + 152, sx_live[i] | (sx_dead[i] << 1));
        i = i + 1;
    }
    tr_na = sx_n;
    // walking the journal back, the earliest entry of each kind wins
    let j = jr_n;
    while j > 0 fuel SX_JMAX {
        j = j - 1;
        let k = jr_k[j];
        let a = jr_a[j];
        let w = jr_w + 32 * j;
        if k == J_BAL {
            sx_wcopy(tr_acct(a) + 32, w);
        } else if k == J_NONCE {
            store64(tr_acct(a) + 96, jr_b[j]);
        } else if k == J_CODE {
            store64(tr_acct(a) + 112, jr_b[j]);
            store64(tr_acct(a) + 120, load64(w));
        } else if k == J_LIVE {
            store64(tr_acct(a) + 152, (load64(tr_acct(a) + 152) & 2) | (jr_b[j] & 1));
        }
    }
    let e = 0;
    while e < sx_sn fuel SX_MAXS {
        if e == TR_MAXS {
            tr_over = 1;
            break;
        }
        let a = sx_ent(e);
        let s = tr_slot(e);
        store64(s, load64(a));
        sx_wcopy(s + 8, a + 8);
        if load64(a + 120) == 1 {
            sx_wcopy(s + 40, a + 160);       // masked (created over storage): the prior original
        } else {
            sx_wcopy(s + 40, a + 72);
        }
        sx_wcopy(s + 72, a + 40);
        tr_ns = e + 1;
        e = e + 1;
    }
    return 0;
}

// sx_tx_end, after it: the values the transaction leaves (deleted accounts
// read as empty).
fn tr_state_post() -> u64 {
    let i = 0;
    while i < tr_na fuel SX_MAXA {
        let r = tr_acct(i);
        sx_wcopy(r + 64, sx_bal + 32 * i);
        store64(r + 104, sx_nonce[i]);
        store64(r + 128, sx_code[i]);
        store64(r + 136, sx_clen[i]);
        store64(r + 144, sx_live[i] | (sx_gone[i] << 1) | (sx_new[i] << 2));
        i = i + 1;
    }
    let e = 0;
    while e < tr_ns fuel SX_MAXS {
        sx_wcopy(tr_slot(e) + 72, sx_ent(e) + 40);
        e = e + 1;
    }
    tr_post = 1;
    return 0;
}
