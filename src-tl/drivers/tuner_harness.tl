// tuner harness driver: one fuzz input of tempoxyz/tuner's Tempo harness ABI
// (tempo-fuzz-types' TempoHarnessInput, State and Blockchain modes) executed
// by the node's import pipeline. scripts/tuner/build.sh builds it over the
// sources of drivers/node_import.tl with STATE_FILES=full (docs/FUZZ.md).
//
// tuner loads harnesses as shared libraries. The shared library that runs
// this program (it lives in tuner's tree, not here) turns each bincode input
// into the request below, runs this program once per input with the request
// on stdin, and turns the response back into a TempoHarnessOutcome. The
// request is line-framed, one record per line, with hex fields as
// src-tl/node/fetch.sh writes them, in this order:
//
//   C <chain id>                           the input's chain id
//   V <ordinal> <timestamp>                the whole fork schedule (1 = T0
//                                          .. 19 = T15, node/import.tl
//                                          imp_v_line)
//   E <epoch length>                       the dev genesis' epoch length
//   A <addr> <balance32> <nonce> <code>    a pre-state account: the dev
//   S <addr> <slot32> <value32>            genesis alloc with the input's
//                                          accounts over it (an account's
//                                          slots follow its A line)
//   Z <block> <k> <addr>                   sender k of block b as the input
//                                          gives it (optional)
//   R <raw block hex>                      a block, in order (at most
//                                          TH_MAXB)
//   T <tx>                                 Transaction mode instead: one
//                                          transaction (as a block body holds
//                                          it) to decode and recover only
//
// The blocks run as tempo's fuzz engine runs them (crates/fuzz-engine
// execute.rs): every block decodes and every sender recovers before any
// block executes. Then each block's header is checked on its own (no parent:
// the harness builds context headers without one), its body against the
// header, and its transactions execute in build mode (node/import.tl
// imp_build: the header's gas used, receipts root, bloom and state root are
// the block's outputs, not checks; imp_build_sys: a pre-T4 block's system
// txs are validated and run as import runs them), stopping at the first
// block that fails.
// The response:
//
//   P <block> decode                       block b (or one of its txs) does
//                                          not decode: nothing executed
//   P <block> sender <k>                   sender k of block b does not
//                                          recover: nothing executed
//   M <block> <k> <addr>                   the sender recovered for a Z line
//                                          that names another
//   G <root>                               the pre-state's root
//   X <block> <k> <status> <gas used> <cumulative gas> <log list rlp>
//                                          a receipt
//   W <block> <state root> <gas used>      block b applied
//   K <block> <code> <tx>                  block b failed with ImpErr code
//                                          (tx: imp_bad_tx, 2^64 - 1 none);
//                                          its writes are dropped
//   T decode | T <type> <sender> | T <type> -
//                                          Transaction mode: the tx does not
//                                          decode, or its type and sender (-:
//                                          the sender does not recover)
//   D                                      the end
//
//   E <code>                               the request cannot run: 4 an
//                                          unknown tag, 5 a token past its
//                                          buffer, 6 past TH_MAXB blocks or
//                                          TH_MAXZ senders, 7 receipts past
//                                          the kept capacity, 41 a bad V line
// (a malformed hex token still exits 5 in vectors.tl's get_hex).

@deterministic;

const TH_PC = 1048576;   // an A line's code bytes
const TH_MAXB = 64;      // blocks per input
const TH_MAXZ = 4096;    // Z lines per input
var th_raw: [u8; RAW_CAP];
var th_pa: [u8; 64];
var th_pb: [u8; 64];
var th_pv: [u8; 64];
var th_pc: [u8; TH_PC];
var th_snd: [u8; 32];
var th_root: [u8; 32];
var th_roff: [u64; TH_MAXB];       // the input offset of each R line's block hex
var th_nb: u64;
var th_zb: [u64; TH_MAXZ];         // Z lines: block, tx index, sender
var th_zk: [u64; TH_MAXZ];
var th_za: [u8; 81920];            // 20 bytes each (TH_MAXZ)
var th_nz: u64;

// A request this driver cannot run (an unknown tag, a bad V line, past
// TH_MAXB blocks or TH_MAXZ senders, a token past its buffer, receipts
// past the kept capacity): "E <code>" and the end, so the caller refuses
// the input. 0.
fn th_err(code: u64) -> u64 {
    put('E'); put(' '); put_num(code); put('\n');
    put('D'); put('\n');
    flush();
    return 0;
}

// Decodes the block of R line b into the codec pool (slot 0): 0, or 1 when it
// does not decode whole (trailing bytes, a capacity limit, a tx that does not
// decode).
fn th_decode(b: u64) -> u64 {
    if b >= TH_MAXB {
        return 1;
    }
    ip = th_roff[b];
    let n = get_hex(bufaddr(th_raw), RAW_CAP);
    if n > RAW_CAP {
        return 1;
    }
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let e = dec_field(DEC_DEP, FieldKind.Struct, S_BLOCK, 0, bufaddr(th_raw), n);
    if e != 0 || cap_full != 0 || rd_end != wadd(bufaddr(th_raw), n) {
        return 1;
    }
    let txs = fld(0, B_TXS);
    let nt = pool_l(txs);
    let k = 0;
    while k < nt && k < IMP_MAX_TX fuel IMP_MAX_TX {
        if dec_txl(wadd(pool_v(txs), k)) != 0 {
            return 1;
        }
        k = k + 1;
    }
    return 0;
}

// The Z line's sender of tx k of block b into th_pa: 1, or 0 when none.
fn th_given(b: u64, k: u64) -> u64 {
    let z = 0;
    let nz = th_nz;
    while z < nz && z < TH_MAXZ fuel TH_MAXZ {
        if th_zb[z] == b && th_zk[z] == k {
            let i = 0;
            while i < 20 fuel 20 {
                th_pa[i] = th_za[z * 20 + i];
                i = i + 1;
            }
            return 1;
        }
        z = z + 1;
    }
    return 0;
}

@total fn th_word(w: u64) -> u64 {
    put(' ');
    if w == 0 {
        put('d'); put('e'); put('c'); put('o'); put('d'); put('e');
    } else {
        put('s'); put('e'); put('n'); put('d'); put('e'); put('r');
    }
    return 0;
}

// The checks tempo's engine makes before it executes any block (execute.rs
// prepare and recover_block): every block decodes, then every sender
// recovers. 0, else its P line is printed and 1 returned.
fn th_prepare() -> u64 {
    let b = 0;
    let nb = th_nb;
    while b < nb && b < TH_MAXB fuel TH_MAXB {
        if th_decode(b) != 0 {
            put('P'); put(' '); put_num(b); th_word(0); put('\n');
            return 1;
        }
        b = b + 1;
    }
    b = 0;
    while b < nb && b < TH_MAXB fuel TH_MAXB {
        th_decode(b);
        let txs = fld(0, B_TXS);
        let nt = pool_l(txs);
        let k = 0;
        while k < nt && k < IMP_MAX_TX fuel IMP_MAX_TX {
            let t = wadd(pool_v(txs), k);
            let given = th_given(b, k);
            let rc = recover_sender(t, bufaddr(th_snd));
            if rc != IfRes.Ok {
                if given == 0 {
                    put('P'); put(' '); put_num(b); th_word(1); put(' '); put_num(k); put('\n');
                    return 1;
                }
            } else if given == 1 && mem_eq(bufaddr(th_snd), bufaddr(th_pa), 20) == 0 {
                put('M'); put(' '); put_num(b); put(' '); put_num(k); put(' ');
                put_hex(bufaddr(th_snd), 20); put('\n');
            }
            k = k + 1;
        }
        b = b + 1;
    }
    return 0;
}

// Each kept receipt of block b (node/import.tl imp_keep_tx) as an X line.
fn th_receipts(b: u64) -> u64 {
    let n = imp_kept_n;
    let used = imp_kept_used;
    if n > IMP_MAX_TX || used > IMP_KEPT_CAP || imp_kept_over != 0 {
        return 1;
    }
    let rec = imp_kept_m();
    let logs = imp_kept_logs_m();
    let k = 0;
    while k < n && k < IMP_MAX_TX fuel IMP_MAX_TX {
        let r = mem_sl(rec, IMP_KEPT_REC, k * 32, 32);
        let off = mem_get_le64(r + 24);
        let end = used;
        if k + 1 < n {
            end = mem_get_le64(mem_sl(rec, IMP_KEPT_REC, (k + 1) * 32, 32) + 24);
        }
        if off > end || end > used {
            return 1;
        }
        put('X'); put(' '); put_num(b); put(' '); put_num(k); put(' ');
        put_num(mem_get_le64(r)); put(' ');
        put_num(mem_get_le64(r + 16)); put(' ');
        put_num(mem_get_le64(r + 8)); put(' ');
        let ll = end - off;
        if ll > IMP_KEPT_CAP {
            return 1;
        }
        let lp = mem_sl(logs, IMP_KEPT_CAP, off, ll);
        put_hex(lp, ll);
        put('\n');
        k = k + 1;
    }
    return 0;
}

// Transaction mode: the T line's transaction decoded and its sender
// recovered (tempo's engine execute.rs transaction), its T line printed.
fn th_tx() -> u64 {
    let n = get_hex(bufaddr(th_raw), RAW_CAP);
    pn = 1;
    codec_err = 0;
    cap_full = 0;
    let t = pool_alloc(1);
    put('T');
    let e = 1;
    if n <= RAW_CAP {
        e = dec_field(DEC_DEP, FieldKind.Tx, 0, t, bufaddr(th_raw), n);
    }
    if e != 0 || cap_full != 0 || rd_end != wadd(bufaddr(th_raw), n) || dec_txl(t) != 0 {
        th_word(0);
        put('\n');
        return 0;
    }
    put(' '); put_num(pool_o(t)); put(' ');
    if recover_sender(t, bufaddr(th_snd)) != IfRes.Ok {
        put('-');
    } else {
        put_hex(bufaddr(th_snd), 20);
    }
    put('\n');
    return 0;
}

// Runs block b on the state the blocks before it left: 0 when it applied.
fn th_block(b: u64) -> u64 {
    th_decode(b);
    imp_seal(0);
    let hdr = fld(0, 0);
    let e = imp_header_alone(hdr);
    if e == 0 {
        e = imp_body(0);
    }
    if e == 0 {
        e = imp_execute(0);
    }
    if e != 0 {
        state_abort();
        put('K'); put(' '); put_num(b); put(' '); put_num(e); put(' '); put_num(imp_bad_tx); put('\n');
        return 1;
    }
    state_commit();
    if th_receipts(b) != 0 {
        th_err(7);
        return 1;
    }
    mem_copy(imp_p_sroot_m(), imp_root_m(), 32);
    put('W'); put(' '); put_num(b); put(' '); put_hex(imp_root_m(), 32); put(' '); put_num(imp_b_gas); put('\n');
    return 0;
}

fn main() -> u64 {
    hash_use_jit();                  // crypto/hash_jit.tl: generated keccak and sha256
    tempo_schemas();
    read_in();
    if in_trunc != InTrunc.Whole {
        return th_err(5);
    }
    let chain = 4217;
    let it = 0;
    while it < 100000000 fuel 100000000 {
        it = it + 1;
        let tag = get_tag();
        if tag == 0 {
            break;
        }
        if tag == 'C' {
            chain = get_dec();
        } else if tag == 'V' {
            if imp_v_line() != 0 {
                return th_err(41);
            }
        } else if tag == 'E' {
            if_epoch_len = get_dec();
        } else if tag == 'A' {
            get_hex(bufaddr(th_pa), 64);
            get_hex(bufaddr(th_pb), 64);
            let nonce = get_dec();
            let cl = get_hex(bufaddr(th_pc), TH_PC);
            if cl > TH_PC {
                return th_err(5);
            }
            prestate_account(bufaddr(th_pa), bufaddr(th_pb), nonce, bufaddr(th_pc), cl);
        } else if tag == 'S' {
            get_hex(bufaddr(th_pa), 64);
            get_hex(bufaddr(th_pb), 64);
            get_hex(bufaddr(th_pv), 64);
            prestate_slot(bufaddr(th_pa), bufaddr(th_pb), bufaddr(th_pv));
        } else if tag == 'Z' {
            let z = th_nz;
            if z >= TH_MAXZ {
                return th_err(6);
            }
            th_zb[z] = get_dec();
            th_zk[z] = get_dec();
            get_hex(bufaddr(th_pa), 64);
            let i = 0;
            while i < 20 fuel 20 {
                th_za[z * 20 + i] = th_pa[i];
                i = i + 1;
            }
            th_nz = z + 1;
        } else if tag == 'T' {
            th_tx();
            put('D'); put('\n');
            flush();
            return 0;
        } else if tag == 'R' {
            let b = th_nb;
            if b >= TH_MAXB {
                return th_err(6);
            }
            skip_sp();
            th_roff[b] = ip;
            th_nb = b + 1;
            skip_line();
        } else {
            return th_err(4);
        }
    }
    imp_init(imp_sched_spec(chain));
    imp_build = 1;
    imp_build_sys = ImpSysTx.Run;
    imp_b_skip = 0;
    imp_keep = 1;
    if_txquiet = 1;
    if th_prepare() != 0 {
        put('D'); put('\n');
        flush();
        return 0;
    }
    // the pre-state sealed (node/state_full.tl prestate_reset), its root the
    // first block's parent root
    prestate_reset();
    state_root(bufaddr(th_root));
    mem_copy(imp_p_sroot_m(), bufaddr(th_root), 32);
    put('G'); put(' '); put_hex(bufaddr(th_root), 32); put('\n');
    let b = 0;
    let nb = th_nb;
    while b < nb && b < TH_MAXB fuel TH_MAXB {
        if th_block(b) != 0 {
            break;
        }
        b = b + 1;
    }
    put('D'); put('\n');
    flush();
    return 0;
}
