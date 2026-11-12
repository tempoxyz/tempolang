// The oracle's replay driver core (build after rt.tl u256.tl lex.tl
// parse.tl num.tl prover.tl check.tl interp.tl sys.tl; the driver is
// drivers/oracle_replay.tl). It reads a trace of the tl-ref wire protocol
// (oracle/PROTOCOL.md, v1: "TLORTRC1" then request and reply frames in
// pairs) and replays it through interp.tl:
//
//   - CELLS (m > 0) sets the cell list, CELLS (m = 0) reuses it; its reply
//     is compared with the state after an OP, and loaded otherwise
//     (genesis, ENV, REGRANT);
//   - EXTERNS writes every extern cell of its reply;
//   - OP runs the op by name and compares the outcome: OK, or REVERT with
//     the same reason name.
//
// Each mismatch prints one "divergence" line (step, op, cell or outcome, tl
// value, reference value) and the reference's value is loaded, so a
// divergence is counted once. Frames are read through a fixed buffer, so a
// trace of any length streams.

const TR_BUF = 1048576;
const MAX_CELLS = 65536;
const FW_CAP = 196608;
const TR_FUEL = 4000000000;

const T_NEW = 1;
const T_OP = 2;
const T_CELLS = 3;
const T_EXTERNS = 4;
const T_ENV = 5;
const T_REGRANT = 6;
const T_COUNTER = 7;

// What the last request was, for the CELLS that follow it.
const LAST_LOAD = 0;
const LAST_OP = 1;

// Every message, one string (tl0 has string initializers, not string
// expressions): put_msg(offset, length) prints a slice of it.
const MSG_LEN = 617;
var msgs: [u8; MSG_LEN] = "replay: cannot read the trace\nreplay: truncated frame header\nreplay: frame too long\nreplay: truncated frame\ndivergence step  op replay: bad CELLS request\nreplay: state not in the program: replay: CELLS reply does not match its list\ncell  tl  ref replay: bad EXTERNS reply\nreplay: extern not in the program: okrevert fault overflowfault underflowerror  outcome tl not-in-program ref outcome tl replay: not a TLORTRC1 trace\nreplay: request without a reply\nreplay: unknown request tag replay:  ops,  matched,  divergences ( cells)\nscan:  ops ( ok,  revert,  error),  env,  regrant,  externs,  cells requests over  cells\n";

fn put_msg(o: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MSG_LEN {
        put(msgs[o + i]);
        i = i + 1;
    }
    return 0;
}

var tr_fd: u64;
var tr_buf: u64;
var tr_len: u64;
var tr_pos: u64;
var tr_eof: u64;

// The request and reply frames of the current pair: tag, word count and
// words (4 limbs each) in the arena.
var rq_tag: u64;
var rq_n: u64;
var rq_w: u64;
var rp_tag: u64;
var rp_n: u64;
var rp_w: u64;

// The cell list: state index and key limbs (k0 then k1) per cell.
var cl_n: u64;
var cl_st: [u64; MAX_CELLS];
var cl_k: u64;

var rp_ops: u64;
var rp_matched: u64;
var rp_div: u64;
var rp_steps: u64;
var rp_pending: u64;
var rp_bad: u64;
var rp_op: u64;
var rp_step: u64;
var rp_last: u64;
var rp_cells: u64;

fn tr_die(code: u64) -> u64 {
    flush();
    exit(code);
    return 0;
}

// Make k bytes available at tr_pos; 1 when they are.
fn tr_ensure(k: u64) -> u64 {
    if tr_len - tr_pos >= k {
        return 1;
    }
    if tr_eof {
        return 0;
    }
    let rem = tr_len - tr_pos;
    let i = 0;
    while i < rem fuel 64 {
        store8(tr_buf + i, load8(tr_buf + tr_pos + i));
        i = i + 1;
    }
    tr_len = rem;
    tr_pos = 0;
    while tr_len < TR_BUF fuel TR_BUF {
        let r = syscall6(SYS_READ, tr_fd, tr_buf + tr_len, TR_BUF - tr_len, 0, 0, 0);
        if slt(r, 0) == 1 {
            rp_msg_read();
            tr_die(2);
        }
        if r == 0 {
            tr_eof = 1;
            break;
        }
        tr_len = tr_len + r;
    }
    return tr_len - tr_pos >= k;
}

fn rp_msg_read() -> u64 {
    put_msg(0, 30); // "replay: cannot read the trace\n"
    return 0;
}


// Read one frame into (tag, n, words at w); 0 at a clean end of file.
var fr_tag: u64;
var fr_n: u64;
fn tr_frame(w: u64) -> u64 {
    if !tr_ensure(8) {
        if tr_len != tr_pos {
            put_msg(30, 31); // "replay: truncated frame header\n"
            tr_die(2);
        }
        return 0;
    }
    let h = load64(tr_buf + tr_pos);
    tr_pos = tr_pos + 8;
    fr_tag = h & M32;
    fr_n = h >> 32;
    if fr_n > FW_CAP {
        put_msg(61, 23); // "replay: frame too long\n"
        tr_die(2);
    }
    let i = 0;
    while i < fr_n fuel FW_CAP {
        if !tr_ensure(32) {
            put_msg(84, 24); // "replay: truncated frame\n"
            tr_die(2);
        }
        let j = 0;
        while j < 4 fuel 4 {
            store64(w + i * 32 + j * 8, load64(tr_buf + tr_pos + j * 8));
            j = j + 1;
        }
        tr_pos = tr_pos + 32;
        i = i + 1;
    }
    return 1;
}

// Byte i of the name word at w.
fn nm_byte(w: u64, i: u64) -> u64 {
    return (load64(w + (i / 8) * 8) >> ((i % 8) * 8)) & 255;
}

// Whether the name word at w spells src[s..e].
fn nm_eq(w: u64, s: u64, e: u64) -> u64 {
    if e - s > 32 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        let b = nm_byte(w, i);
        if i < e - s {
            if b != src[s + i] {
                return 0;
            }
        } else if b != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn put_nm(w: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let b = nm_byte(w, i);
        if b == 0 {
            break;
        }
        put(b);
        i = i + 1;
    }
    return 0;
}

fn put_hexd(d: u64) -> u64 {
    if d < 10 {
        return put('0' + d);
    }
    return put('a' + d - 10);
}

// A word (4 limbs at w) as 0x hex without leading zeros.
fn put_hex(w: u64) -> u64 {
    put('0');
    put('x');
    let started = 0;
    let i = 64;
    while i > 0 fuel 64 {
        i = i - 1;
        let d = (load64(w + (i / 16) * 8) >> ((i % 16) * 4)) & 15;
        if d != 0 || started || i == 0 {
            put_hexd(d);
            started = 1;
        }
    }
    return 0;
}

// The same, for a limb slot.
var hx: [u8; 32];
fn put_hex_slot(a: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        store64(bufaddr(hx) + j * 8, limb[a * 4 + j]);
        j = j + 1;
    }
    return put_hex(bufaddr(hx));
}

// The state whose name is the word at w, or NIL.
fn rp_find_state(w: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if nm_eq(w, st_s[i], st_e[i]) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

fn rp_find_op(w: u64) -> u64 {
    let i = 0;
    while i < n_ops fuel MAX_OPS {
        if nm_eq(w, op_s[i], op_e[i]) {
            return i;
        }
        i = i + 1;
    }
    return NIL;
}

// Limb slot d = the word at w.
fn slot_from(d: u64, w: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        limb[d * 4 + j] = load64(w + j * 8);
        j = j + 1;
    }
    return 0;
}

fn slot_eq_word(a: u64, w: u64) -> u64 {
    let j = 0;
    while j < 4 fuel 4 {
        if limb[a * 4 + j] != load64(w + j * 8) {
            return 0;
        }
        j = j + 1;
    }
    return 1;
}

// Keys of cell c into IS_K0, IS_K1.
fn cell_keys(c: u64) -> u64 {
    slot_from(IS_K0, cl_k + c * 64);
    slot_from(IS_K1, cl_k + c * 64 + 32);
    return 0;
}

fn put_cell(c: u64) -> u64 {
    let s = cl_st[c];
    put_src(st_s[s], st_e[s]);
    if st_kind[s] >= 1 {
        put('[');
        put_hex(cl_k + c * 64);
        put(']');
    }
    if st_kind[s] == 2 {
        put('[');
        put_hex(cl_k + c * 64 + 32);
        put(']');
    }
    return 0;
}

fn put_div_head() -> u64 {
    put_msg(108, 16); // "divergence step "
    put_num(rp_step);
    put_msg(124, 4); // " op "
    put_src(op_s[rp_op], op_e[rp_op]);
    return put(' ');
}

// A CELLS request with m > 0 sets the list.
fn set_list() -> u64 {
    if rq_n % 3 != 0 || rq_n / 3 > MAX_CELLS {
        put_msg(128, 26); // "replay: bad CELLS request\n"
        tr_die(2);
    }
    cl_n = rq_n / 3;
    let c = 0;
    while c < cl_n fuel MAX_CELLS {
        let w = rq_w + c * 96;
        let s = rp_find_state(w);
        if s == NIL {
            put_msg(154, 34); // "replay: state not in the program: "
            put_nm(w);
            put('\n');
            tr_die(2);
        }
        cl_st[c] = s;
        let j = 0;
        while j < 8 fuel 8 {
            store64(cl_k + c * 64 + j * 8, load64(w + 32 + j * 8));
            j = j + 1;
        }
        c = c + 1;
    }
    return 0;
}

// Compare (cmp = 1) or load the reply's values into the state.
fn do_cells(cmp: u64) -> u64 {
    if rp_tag != 0 || rp_n != cl_n {
        put_msg(188, 44); // "replay: CELLS reply does not match its list\n"
        tr_die(2);
    }
    let c = 0;
    while c < cl_n fuel MAX_CELLS {
        let w = rp_w + c * 32;
        cell_keys(c);
        if cmp {
            st_get(IS_V, cl_st[c], IS_K0, IS_K1);
            if !slot_eq_word(IS_V, w) {
                put_div_head();
                put_msg(232, 5); // "cell "
                put_cell(c);
                put_msg(237, 4); // " tl "
                put_hex_slot(IS_V);
                put_msg(241, 5); // " ref "
                put_hex(w);
                put('\n');
                rp_bad = 1;
                rp_cells = rp_cells + 1;
                cell_keys(c);
            }
        }
        slot_from(IS_V, w);
        st_put(cl_st[c], IS_K0, IS_K1, IS_V);
        c = c + 1;
    }
    return 0;
}

fn do_externs() -> u64 {
    if rp_tag != 0 || rp_n % 3 != 0 {
        put_msg(246, 26); // "replay: bad EXTERNS reply\n"
        tr_die(2);
    }
    let i = 0;
    while i < rp_n / 3 fuel MAX_CELLS {
        let w = rp_w + i * 96;
        let s = rp_find_state(w);
        if s == NIL {
            put_msg(272, 35); // "replay: extern not in the program: "
            put_nm(w);
            put('\n');
            tr_die(2);
        }
        slot_from(IS_K0, w + 32);
        u_zero(IS_K1);
        slot_from(IS_V, w + 64);
        st_put(s, IS_K0, IS_K1, IS_V);
        i = i + 1;
    }
    return 0;
}

// Close the pending op: matched unless a mismatch was reported.
fn finish_op() -> u64 {
    if rp_pending {
        if rp_bad {
            rp_div = rp_div + 1;
        } else {
            rp_matched = rp_matched + 1;
        }
    }
    rp_pending = 0;
    rp_bad = 0;
    return 0;
}

fn put_tl_outcome(r: u64) -> u64 {
    if r == STOP_NONE {
        return put_msg(307, 2); // "ok"
    }
    if r == STOP_REVERT {
        put_msg(309, 7); // "revert "
        return put_src(stop_s, stop_e);
    }
    if r == STOP_OVERFLOW {
        return put_msg(316, 14); // "fault overflow"
    }
    return put_msg(330, 15); // "fault underflow"
}

fn put_ref_outcome() -> u64 {
    if rp_tag == 0 {
        return put_msg(307, 2); // "ok"
    }
    if rp_tag == 1 && rp_n >= 1 {
        put_msg(309, 7); // "revert "
        return put_nm(rp_w);
    }
    put_msg(345, 6); // "error "
    let i = 0;
    while i < rp_n fuel FW_CAP {
        put_nm(rp_w + i * 32);
        i = i + 1;
    }
    return 0;
}

fn do_op() -> u64 {
    rp_ops = rp_ops + 1;
    rp_step = rp_steps;
    rp_steps = rp_steps + 1;
    rp_pending = 1;
    rp_bad = 0;
    let op = NIL;
    if rq_n >= 1 {
        op = rp_find_op(rq_w);
    }
    if op == NIL || rq_n != op_np[op] + 1 {
        put_msg(108, 16); // "divergence step "
        put_num(rp_step);
        put_msg(124, 4); // " op "
        if rq_n >= 1 {
            put_nm(rq_w);
        }
        put_msg(351, 31); // " outcome tl not-in-program ref "
        put_ref_outcome();
        put('\n');
        rp_bad = 1;
        rp_op = NIL;
        return 0;
    }
    rp_op = op;
    let p = 0;
    while p < op_np[op] fuel MAX_PARAMS {
        slot_from(IS_ARG + p, rq_w + (p + 1) * 32);
        p = p + 1;
    }
    let r = interp_call(op);
    let same = 0;
    if rp_tag == 0 {
        same = r == STOP_NONE;
    } else if rp_tag == 1 && rp_n >= 1 {
        same = r == STOP_REVERT && nm_eq(rp_w, stop_s, stop_e);
    }
    if !same {
        put_div_head();
        put_msg(382, 11); // "outcome tl "
        put_tl_outcome(r);
        put_msg(241, 5); // " ref "
        put_ref_outcome();
        put('\n');
        rp_bad = 1;
    }
    return 0;
}

// Replay the trace at path; returns the number of divergent ops.
fn replay(path: u64) -> u64 {
    tr_fd = syscall6(SYS_OPEN, path, 0, 0, 0, 0, 0);
    if slt(tr_fd, 0) == 1 {
        rp_msg_read();
        tr_die(2);
    }
    tr_buf = arena_alloc(TR_BUF + 64);
    rq_w = arena_alloc(FW_CAP * 32);
    rp_w = arena_alloc(FW_CAP * 32);
    cl_k = arena_alloc(MAX_CELLS * 64);
    if !tr_ensure(8) || load64(tr_buf) != 0x31435254524f4c54 {
        put_msg(393, 29); // "replay: not a TLORTRC1 trace\n"
        tr_die(2);
    }
    tr_pos = 8;
    rp_last = LAST_LOAD;
    while 1 fuel TR_FUEL {
        if !tr_frame(rq_w) {
            break;
        }
        rq_tag = fr_tag;
        rq_n = fr_n;
        if !tr_frame(rp_w) {
            put_msg(422, 32); // "replay: request without a reply\n"
            tr_die(2);
        }
        rp_tag = fr_tag;
        rp_n = fr_n;
        if rq_tag == T_CELLS {
            if rq_n > 0 {
                set_list();
            }
            do_cells(rp_last == LAST_OP && rp_op != NIL);
            finish_op();
            rp_last = LAST_LOAD;
        } else {
            finish_op();
            if rq_tag == T_OP {
                do_op();
                rp_last = LAST_OP;
            } else if rq_tag == T_EXTERNS {
                do_externs();
            } else if rq_tag == T_ENV {
                rp_steps = rp_steps + 1;
                rp_last = LAST_LOAD;
            } else if rq_tag == T_NEW || rq_tag == T_REGRANT || rq_tag == T_COUNTER {
                rp_last = LAST_LOAD;
            } else {
                put_msg(454, 28); // "replay: unknown request tag "
                put_num(rq_tag);
                put('\n');
                tr_die(2);
            }
        }
    }
    finish_op();
    sys_close(tr_fd);
    put_msg(482, 8); // "replay: "
    put_num(rp_ops);
    put_msg(490, 6); // " ops, "
    put_num(rp_matched);
    put_msg(496, 10); // " matched, "
    put_num(rp_div);
    put_msg(506, 14); // " divergences ("
    put_num(rp_cells);
    put_msg(520, 8); // " cells)\n"
    return rp_div;
}

// Read the trace at path without a program: check its framing and count
// requests by kind and OP replies by status. Prints "scan: ..." and returns
// 0 (a malformed trace exits 2 in tr_frame).
var sc_req: [u64; 8];
var sc_ok: u64;
var sc_rev: u64;
var sc_err: u64;
var sc_cells: u64;
fn scan(path: u64) -> u64 {
    tr_fd = syscall6(SYS_OPEN, path, 0, 0, 0, 0, 0);
    if slt(tr_fd, 0) == 1 {
        rp_msg_read();
        tr_die(2);
    }
    tr_buf = arena_alloc(TR_BUF + 64);
    rq_w = arena_alloc(FW_CAP * 32);
    rp_w = arena_alloc(FW_CAP * 32);
    if !tr_ensure(8) || load64(tr_buf) != 0x31435254524f4c54 {
        put_msg(393, 29); // "replay: not a TLORTRC1 trace\n"
        tr_die(2);
    }
    tr_pos = 8;
    while 1 fuel TR_FUEL {
        if !tr_frame(rq_w) {
            break;
        }
        rq_tag = fr_tag;
        rq_n = fr_n;
        if !tr_frame(rp_w) {
            put_msg(422, 32); // "replay: request without a reply\n"
            tr_die(2);
        }
        if rq_tag < 8 {
            sc_req[rq_tag] = sc_req[rq_tag] + 1;
        }
        if rq_tag == T_CELLS && rq_n > 0 {
            sc_cells = rq_n / 3;
        }
        if rq_tag == T_OP {
            if fr_tag == 0 {
                sc_ok = sc_ok + 1;
            } else if fr_tag == 1 {
                sc_rev = sc_rev + 1;
            } else {
                sc_err = sc_err + 1;
            }
        }
    }
    put_msg(528, 6); // "scan: "
    put_num(sc_req[T_OP]);
    put_msg(534, 6); // " ops ("
    put_num(sc_ok);
    put_msg(540, 5); // " ok, "
    put_num(sc_rev);
    put_msg(545, 9); // " revert, "
    put_num(sc_err);
    put_msg(554, 9); // " error), "
    put_num(sc_req[T_ENV]);
    put_msg(563, 6); // " env, "
    put_num(sc_req[T_REGRANT]);
    put_msg(569, 10); // " regrant, "
    put_num(sc_req[T_EXTERNS]);
    put_msg(579, 10); // " externs, "
    put_num(sc_req[T_CELLS]);
    put_msg(589, 21); // " cells requests over "
    put_num(sc_cells);
    put_msg(610, 7); // " cells\n"
    return 0;
}
