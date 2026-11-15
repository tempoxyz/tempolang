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
const TR_FS = 328;           // frame record bytes
const TR_FSW = 41;           // TR_FS / 8 words
const TR_FW = 10747904;      // TR_MAXF * TR_FSW: frame table words
const TRF_PARENT = 0;        // parent frame + 1, 0 for a root
const TRF_KIND = 8;          // TraceKind
const TRF_DEPTH = 16;
const TRF_GAS = 24;          // gas the frame was given
const TRF_LEFT = 32;         // gas it returned
const TRF_IN = 40;           // heap offset, length
const TRF_INN = 48;
const TRF_OUT = 56;
const TRF_OUTN = 64;
const TRF_ST = 72;           // EV_OK / EV_REVERT / EV_ERR (EV_CONT while open)
const TRF_HALT = 80;         // the Halt of a frame that did not succeed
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
const TRF_CSTEP = 296;       // the parent's step that made the call + 1 (vmTrace)
const TRF_CODE_OFF = 304;    // the code the frame ran (heap offset, length; vmTrace)
const TRF_CODE_LEN = 312;
const TRF_LOGK = 320;        // logs counted when the frame began (a failed frame takes its own back)

// A frame's kind (TRF_KIND); the RPC's kind tables are indexed by it.
enum TraceKind {
    Call,
    StaticCall,
    DelegateCall,
    CallCode,
    Create,
    Create2,
    SelfDestruct,
}

// How a frame that did not succeed ended (TRF_HALT), as revm's
// InstructionResult; the RPC's name tables (node/rpc_trace*.tl) are
// indexed by it and list every variant (tl0c/enum.tl).
enum Halt {
    None,
    Revert,
    OutOfGas,
    OpcodeNotFound,
    InvalidFE,
    StackUnderflow,
    StackOverflow,
    InvalidJump,
    StaticChange,
    CodeSizeLimit,
    StartsWithEF,
    Collision,
    CallTooDeep,
    OutOfFunds,
    OutOfOffset,
    NonceOverflow,
}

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
@capacity(TR_MAXF, fatal) var tr_nf: u64;
var tr_cur: u64;             // open frame + 1
var tr_heap: u64;
var tr_hp: u64;
var tr_l: u64;
@capacity(TR_MAXL, drop) var tr_nl: u64;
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
@total fn tr_addr(d: u64, w: u64) -> u64 {
    w_to_be(tr_tw, 0, w);
    ev_move(d, wadd(tr_tw, 12), 20);
    return 0;
}

// Opens a frame of kind from account word from_w to account word to_w
// carrying value word value_w (0: none), input n bytes at inp, gas.
fn tr_enter(kind: TraceKind, from_w: u64, to_w: u64, value_w: u64, inp: u64, n: u64, gas: Gas) -> u64 {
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
    if ev_trace == 3 && tr_cur != 0 {
        store64(r + TRF_CSTEP, tr_pend[cf_depth]);
    }
    store64(r + TRF_KIND, kind);
    store64(r + TRF_GAS, gas);
    store64(r + TRF_ST, EV_CONT);
    store64(r + TRF_ID, f);
    store64(r + TRF_LOGK, tr_logk);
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
fn tr_exit(st: u64, left: Gas, out: u64, outn: u64) -> u64 {
    if tr_cur == 0 {
        return 0;
    }
    let r = tr_fr(tr_cur - 1);
    store64(r + TRF_ST, st);
    store64(r + TRF_LEFT, left);
    store64(r + TRF_OUT, tr_bytes(out, outn));
    store64(r + TRF_OUTN, outn);
    if st == EV_REVERT {
        store64(r + TRF_HALT, Halt.Revert);
    } else if st == EV_ERR && load64(r + TRF_HALT) == Halt.None {
        store64(r + TRF_HALT, Halt.OutOfGas);
    }
    if st != EV_OK {
        tr_logk = load64(r + TRF_LOGK);  // evm2-inspectors: a failed frame's logs leave the count
    }
    tr_cur = load64(r + TRF_PARENT);
    return 0;
}

// The open frame's halt reason (set before tr_exit; the first one stays).
@total fn tr_fail(h: Halt) -> u64 {
    let cur = tr_cur;
    if cur == 0 {
        return 0;
    }
    if cur > TR_MAXF { rt_fatal(99); return 0; }
    let x = (cur - 1) * TR_FSW + TRF_HALT / 8;
    if span_ld64(tr_f, TR_FW, x) == Halt.None {
        span_st64(tr_f, TR_FW, x, h);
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
@total fn tr_mark_pre() -> u64 {
    let cur = tr_cur;
    if cur != 0 {
        if cur > TR_MAXF { rt_fatal(99); return 0; }
        span_st64(tr_f, TR_FW, (cur - 1) * TR_FSW + TRF_PRE / 8, 1);
    }
    return 0;
}

// Why a frame stopped with EV_ERR at op with gas left and stack height sp
// (evm.tl ev_exec_frame, before it restores the caller): the reasons revm
// names, from the same checks ev_run makes.
// op is a byte, stk an arena stack of at most 1024 words.
@total @pre(op < 256 && sp <= 1024 && stk < 140737488355328) fn tr_halt(op: u64, gas: Gas, sp: u64, stat: u64, stk: u64, rdlen: u64) -> u64 {
    let h = Halt.OutOfGas;
    let t = ev_tab[op];
    // CALL's value word is zero (a CALL that got here has its 7 words)
    let vz = 1;
    if sp >= 3 {
        vz = w_is_zero(stk + 32 * (sp - 3));
    }
    if op == 0xfe {
        h = Halt.InvalidFE;
    } else if op_valid[op] == 0 || t >= EV_TBAD {
        h = Halt.OpcodeNotFound;
    } else if gas < (t & EV_M32) {
        h = Halt.OutOfGas;
    } else if sp < ((t >> 32) & 255) {
        h = Halt.StackUnderflow;
    } else if sp > (t >> 40) {
        h = Halt.StackOverflow;
    } else if op == 0x56 || op == 0x57 {
        h = Halt.InvalidJump;
    } else if stat == 1 && (op == 0x55 || op == 0x5d || (op >= 0xa0 && op <= 0xa4) || op == 0xf0 || op == 0xf5 || op == 0xff) {
        h = Halt.StaticChange;
    } else if stat == 1 && op == 0xf1 && vz == 0 {
        h = Halt.StaticChange;
    } else if op == 0x3e {
        // RETURNDATACOPY past the return data (it has its 3 words)
        if sp < 3 { rt_fatal(99); return 0; }
        let o = stk + 32 * (sp - 2);
        let s = stk + 32 * (sp - 3);
        if w_fits64(o) == 0 || w_fits64(s) == 0 {
            h = Halt.OutOfOffset;
        } else {
            let sl = w_low64(s);
            if sl > rdlen {
                h = Halt.OutOfOffset;
            } else if w_low64(o) > rdlen - sl {
                h = Halt.OutOfOffset;
            }
        }
    }
    return tr_fail(h);
}

// A log the open frame emitted (logs.tl lg_put): k is its index among the
// transaction's logs so far; the record at rec (logs.tl layout) is copied.
fn tr_log(k0: u64, rec: u64) -> u64 {
    let k = tr_logk;                 // the inspector's count: logs of frames that failed are taken back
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

// ---- struct log steps (ev_trace 3) ------------------------------------------------
// evm.tl calls tr_step at every opcode it starts (before its static gas):
// pc, op, gas left, the frame's depth, the refund counter and, as the
// options ask, the stack, memory and return data then. A step's gas cost is
// the gas it took: set when the next step of its frame starts, when its frame
// ends (tr_frame_end) or, for CALL / CREATE, once the gas is forwarded
// (tr_step_cost), as revm's step_end sees it. SLOAD / SSTORE steps keep the
// key and the value stored or pushed (node/rpc_trace_struct.tl decides which
// of them revm's journal records as storage changes).
const TR_MAXST = 2097152;
const TR_STS = 96;           // step: pc | op | gas | cost | depth | refund | stack off | stack words | mem off | mem len | rd off | rd len (each u64, @0..88)
const TR_STSW = 12;          // TR_STS / 8 words
const TR_STW = 25165824;     // TR_MAXST * TR_STSW
const TR_STS2W = 21;         // TR_STS2 / 8 words
const TR_ST2W = 44040192;    // TR_MAXST * TR_STS2W
const TR_STS2 = 168;         // second record: flags | key 32 @8 | value 32 @40 | address 20 @72 | halted @96 | frame + 1 @104 | memory written: offset @112, length @120 (RS_NONE: none) | pushed words: heap offset @128, count @136 | gas after @144 | memory written: heap offset @152, length @160
const TRS_NONE = 18446744073709551615;
const TRSF_COST = 1;         // cost set
const TRSF_SLOAD = 2;        // a storage change: SLOAD (cold)
const TRSF_SSTORE = 4;
const TRSF_PEND = 8;         // a cold SLOAD's value still to read

var tr_st: u64;              // step records
var tr_st2: u64;
@capacity(TR_MAXST, drop) var tr_nst: u64;
var tr_st_stack: u64;        // options: record the stack, memory, return data
var tr_st_mem: u64;
var tr_st_rd: u64;
var tr_st_vm: u64;           // record vmTrace effects (pushes, memory written, gas after)
var tr_pend: [u64; 1026];    // per frame depth: its open step + 1

@once fn tr_steps_init() -> u64 {
    if tr_st == 0 {
        tr_st = rt_mmap(TR_STS * TR_MAXST);
        tr_st2 = rt_mmap(TR_STS2 * TR_MAXST);
    }
    tr_nst = 0;
    let i = 0;
    while i < 1026 fuel 1026 {
        tr_pend[i] = 0;
        i = i + 1;
    }
    return 0;
}

fn tr_sr(i: u64) -> u64 {
    return tr_st + TR_STS * i;
}

fn tr_sr2(i: u64) -> u64 {
    return tr_st2 + TR_STS2 * i;
}

// Ends step i with gas now left.
fn tr_step_end(i: u64, gas: Gas) -> u64 {
    let r = tr_sr(i);
    let r2 = tr_sr2(i);
    let f = load64(r2);
    if (f & TRSF_COST) == 0 {
        let c = 0;
        if load64(r + 16) > gas {
            c = load64(r + 16) - gas;
        }
        store64(r + 24, c);
        store64(r2, f | TRSF_COST);
    }
    if (f & TRSF_PEND) != 0 && cf_sp > 0 {
        w_to_be(r2 + 40, 0, cf_stk + 32 * (cf_sp - 1));
        store64(r2, load64(r2) & (0xffffffffffffffff - TRSF_PEND));
    }
    if tr_st_vm == 1 {
        let op = load64(r + 8);
        let n = ev_out[op];
        if n > cf_sp {
            n = cf_sp;
        }
        store64(r2 + 128, tr_bytes(cf_stk + 32 * (cf_sp - n), 32 * n));
        store64(r2 + 136, n);
        store64(r2 + 144, gas);
        let mo = load64(r2 + 112);
        let ml = load64(r2 + 120);
        if ml != TRS_NONE {
            if op == 0xf1 || op == 0xf2 || op == 0xf4 || op == 0xfa {
                if cf_rdlen < ml {
                    ml = cf_rdlen;     // a call writes back no more than it returned
                }
            }
        }
        if ml == 0 {
            store64(r2 + 120, TRS_NONE);   // a call that wrote nothing back changed no memory
        } else if ml != TRS_NONE {
            let msz = 32 * cf_mwords;
            let d = 0;
            if mo < msz {
                d = msz - mo;
                if ml < d {
                    d = ml;
                }
            }
            store64(r2 + 152, tr_bytes(cf_mem + mo, d));
            store64(r2 + 160, d);
            store64(r2 + 120, ml);
        }
    }
    return 0;
}

// The memory range step op will write (or an MLOAD read), from its operands
// on the stack (revm-inspectors memory_write_range): its offset into
// *off, length returned, TRS_NONE for none.
var tr_moff: u64;
@total fn tr_mem_range(op: u64) -> u64 {
    let a = 0;
    let b = 0;
    let fixed = 0;
    if op == 0x52 || op == 0x51 {
        fixed = 32;
    } else if op == 0x53 {
        fixed = 1;
    } else if op == 0x37 || op == 0x39 || op == 0x3e || op == 0x5e {
        b = 2;
    } else if op == 0x3c {
        a = 1;
        b = 3;
    } else if op == 0xf1 || op == 0xf2 {
        a = 5;
        b = 6;
    } else if op == 0xf4 || op == 0xfa {
        a = 4;
        b = 5;
    } else {
        return TRS_NONE;
    }
    if a > 5 { rt_fatal(99); return TRS_NONE; }
    if b > 6 { rt_fatal(99); return TRS_NONE; }
    let need = b + 1;
    if fixed != 0 {
        need = 1;
    }
    // the running frame's stack: at most 1024 words in user memory
    let sp = cf_sp;
    let stk = cf_stk;
    if sp > 1024 { rt_fatal(99); return TRS_NONE; }
    if stk >= 140737488355328 { rt_fatal(99); return TRS_NONE; }
    if sp < need {
        return TRS_NONE;
    }
    let a1 = a + 1;
    if sp < a1 { rt_fatal(99); return TRS_NONE; }
    let ow = stk + 32 * (sp - a1);
    let len = fixed;
    if fixed == 0 {
        let b1 = b + 1;
        if sp < b1 { rt_fatal(99); return TRS_NONE; }
        let lw = stk + 32 * (sp - b1);
        if w_fits64(lw) == 0 {
            return TRS_NONE;
        }
        len = w_low64(lw);
    }
    if len == 0 || w_fits64(ow) == 0 {
        return TRS_NONE;
    }
    tr_moff = w_low64(ow);
    return len;
}

fn tr_step(pc: u64, op: u64) -> u64 {
    let d = cf_depth;
    if tr_pend[d] != 0 {
        tr_step_end(tr_pend[d] - 1, cf_gas);
        tr_pend[d] = 0;
    }
    if tr_nst == TR_MAXST {
        tr_over = 1;
        return 0;
    }
    let i = tr_nst;
    tr_nst = tr_nst + 1;
    let r = tr_sr(i);
    let r2 = tr_sr2(i);
    store64(r, pc);
    store64(r + 8, op);
    store64(r + 16, cf_gas);
    store64(r + 24, 0);
    store64(r + 32, d + 1 + tr_batch);
    store64(r + 40, sx_refund);
    store64(r + 48, 0);
    store64(r + 56, 0);
    store64(r + 64, 0);
    store64(r + 72, 0);
    store64(r + 80, 0);
    store64(r + 88, 0);
    if tr_st_stack == 1 {
        store64(r + 48, tr_bytes(cf_stk, 32 * cf_sp));
        store64(r + 56, cf_sp);
    }
    if tr_st_mem == 1 {
        store64(r + 64, tr_bytes(cf_mem, 32 * cf_mwords));
        store64(r + 72, 32 * cf_mwords);
    }
    if tr_st_rd == 1 {
        store64(r + 80, tr_bytes(cf_rd, cf_rdlen));
        store64(r + 88, cf_rdlen);
    }
    store64(r2, 0);
    store64(r2 + 96, 0);
    store64(r2 + 104, tr_cur);
    store64(r2 + 120, TRS_NONE);
    store64(r2 + 136, 0);
    store64(r2 + 160, 0);
    if tr_st_vm == 1 {
        let ml = tr_mem_range(op);
        store64(r2 + 112, tr_moff);
        store64(r2 + 120, ml);
    }
    if (op == 0x54 || op == 0x55) && cf_sp >= 1 + (op == 0x55) {
        let k = cf_stk + 32 * (cf_sp - 1);
        w_to_be(r2 + 8, 0, k);
        tr_addr(r2 + 72, acct_addr(cf_self));
        if op == 0x55 {
            w_to_be(r2 + 40, 0, cf_stk + 32 * (cf_sp - 2));
            store64(r2, TRSF_SSTORE);
        } else {
            store64(r2, TRSF_SLOAD | TRSF_PEND);
        }
    }
    tr_pend[d] = i + 1;
    return 0;
}

// The running frame's open step took the gas up to now (a call or create
// forwarded its gas).
@total fn tr_step_cost() -> u64 {
    let d = cf_depth;
    if d >= 1026 { rt_fatal(99); return 0; }
    let pe = tr_pend[d];
    if pe != 0 {
        let i = pe - 1;
        if i >= TR_MAXST { rt_fatal(99); return 0; }
        let f2 = span_ld64(tr_st2, TR_ST2W, i * TR_STS2W);
        if (f2 & TRSF_COST) == 0 {
            let g0 = span_ld64(tr_st, TR_STW, i * TR_STSW + 2);
            let g = cf_gas;
            let c = 0;
            if g0 > g {
                c = g0 - g;
            }
            span_st64(tr_st, TR_STW, i * TR_STSW + 3, c);
            span_st64(tr_st2, TR_ST2W, i * TR_STS2W, f2 | TRSF_COST);
        }
    }
    return 0;
}

// The code the open frame runs (vmTrace), copied.
fn tr_frame_code(code: u64, n: u64) -> u64 {
    if tr_cur == 0 {
        return 0;
    }
    let r = tr_fr(tr_cur - 1);
    store64(r + TRF_CODE_OFF, tr_bytes(code, n));
    store64(r + TRF_CODE_LEN, n);
    return 0;
}

// The running frame ended with status st: its open step ends here (a halt
// names its reason on it).
fn tr_frame_end(st: u64) -> u64 {
    let d = cf_depth;
    if tr_pend[d] != 0 {
        let i = tr_pend[d] - 1;
        tr_step_end(i, cf_gas);
        if st == EV_ERR && tr_cur != 0 {
            store64(tr_sr2(i) + 96, 1);
        }
        tr_pend[d] = 0;
    }
    return 0;
}
@legacy;
