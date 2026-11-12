//! tl-ref (src/bin/tl-ref.rs) and the protocol of oracle/PROTOCOL.md: one
//! live session with the shim as a child process, and a recorded trace
//! replayed through tl's interpreter.

use std::io::{BufReader, Write};
use std::process::{Command, Stdio};

use tempo_chainspec::hardfork::TempoHardfork;
use tempolang::num::U256;
use tl_oracle::{full, proto};

/// Spawn a freshly linked executable, retrying while the kernel still
/// reports it busy (ETXTBSY right after the linker wrote it).
fn spawn(path: &str) -> std::process::Child {
    let mut tries = 0;
    loop {
        match Command::new(path).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Ok(c) => return c,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 50 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
            Err(e) => panic!("spawn {path}: {e}"),
        }
    }
}

#[test]
fn tl_ref_shim_session() {
    let mut child = spawn(env!("CARGO_BIN_EXE_tl-ref"));
    let mut stdin = child.stdin.take().unwrap();
    let mut stdout = BufReader::new(child.stdout.take().unwrap());
    let mut ask = |tag: u32, words: Vec<U256>| {
        proto::write_frame(&mut stdin, &proto::Frame::new(tag, words)).unwrap();
        stdin.flush().unwrap();
        proto::read_frame(&mut stdout).unwrap().expect("reply")
    };
    let n = proto::name;
    let new = ask(proto::NEW, vec![U256::from_u64(15), U256::from_u64(4)]);
    assert_eq!(new.tag, proto::OK);
    let (a0, a1) = (new.words[1], new.words[2]);
    let before = ask(proto::CELLS, vec![n("balance"), a1, U256::ZERO, n("total_supply"), U256::ZERO, U256::ZERO]).words;
    assert_eq!(ask(proto::OP, vec![n("mint"), a0, a1, U256::from_u64(100)]).tag, proto::OK);
    let cells = ask(proto::CELLS, vec![]);
    let plus = |v: U256| v.checked_add(U256::from_u64(100)).unwrap();
    assert_eq!(cells.words, vec![plus(before[0]), plus(before[1])]);
    assert_eq!(ask(proto::CELLS, vec![]).words, cells.words, "m = 0 repeats the list");
    let r = ask(proto::OP, vec![n("transfer"), a1, a0, U256::from_u64(101)]);
    assert_eq!((r.tag, proto::unname(r.words[0])), (proto::REVERT, "InsufficientBalance".to_string()));
    let ext = ask(proto::EXTERNS, vec![]);
    assert!(ext.words.chunks(3).any(|t| proto::unname(t[0]) == "may_send" && t[1] == a1 && t[2] == U256::from_u64(1)));
    assert_eq!(ask(proto::ENV, vec![n("create"), U256::from_u64(1), U256::ZERO, U256::ZERO]).tag, proto::OK);
    assert_eq!(ask(proto::COUNTER, vec![]).words, vec![U256::from_u64(6)]);
    assert_eq!(ask(99, vec![]).tag, proto::ERROR);
    drop(stdin);
    assert!(child.wait().unwrap().success());
}

/// Record a trace from the reference and replay it through tl's interpreter
/// by PROTOCOL.md's rules: every op matches. A trace with one cell changed
/// is caught.
#[test]
fn recorded_trace_replays_on_tl() {
    let prog = full::load_full();
    let mut trace = Vec::new();
    let ops = proto::record(&prog, TempoHardfork::T15, 0x7e57_5000, 600, 4, &mut trace).unwrap();
    assert!(ops > 400);
    let r = proto::replay(&prog, &mut trace.as_slice()).unwrap();
    assert_eq!((r.ops, r.matched), (ops, ops), "{:?}", r.divergences.first());
    // Flip a bit of the first value of the last CELLS reply that follows an OP.
    let mut bad = trace.clone();
    let (mut at, mut pos, mut after_op, mut target) = (8usize, 0usize, false, None);
    let mut r = &trace[8..];
    while let Some(req) = proto::read_frame(&mut r).unwrap() {
        let rep_at = at + 8 + 32 * req.words.len();
        let rep = proto::read_frame(&mut r).unwrap().unwrap();
        if req.tag == proto::CELLS && after_op {
            target = Some(rep_at + 8);
        }
        after_op = req.tag == proto::OP;
        at = rep_at + 8 + 32 * rep.words.len();
        pos += 1;
    }
    assert!(pos > 0);
    bad[target.expect("a CELLS after an OP")] ^= 1;
    let r = proto::replay(&prog, &mut bad.as_slice()).unwrap();
    assert_eq!(r.divergences.len(), 1);
}
