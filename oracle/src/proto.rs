//! The wire protocol of oracle/PROTOCOL.md (v1): binary frames between a
//! driver (tl0, or the Rust replayer below) and the reference.
//!
//! - Server: answers request frames from Tempo's precompile (full::Reference);
//!   src/bin/tl-ref.rs serves it on stdin/stdout.
//! - record: drives a Server with full.rs's generator and writes every
//!   exchange to a trace file.
//! - replay: the trace replayer in Rust on tl's interpreter, the executable
//!   statement of PROTOCOL.md's replay rules that the tl0 driver mirrors.

use std::io::{self, Read, Write};

use tempo_chainspec::hardfork::TempoHardfork;
use tempolang::{ast::Program, interp::Key, num::U256 as TlU256};

use crate::full::{self, Env, Reference, Step, Universe};

pub const MAGIC: &[u8; 8] = b"TLORTRC1";

pub const NEW: u32 = 1;
pub const OP: u32 = 2;
pub const CELLS: u32 = 3;
pub const EXTERNS: u32 = 4;
pub const ENV: u32 = 5;
pub const REGRANT: u32 = 6;
pub const COUNTER: u32 = 7;

pub const OK: u32 = 0;
pub const REVERT: u32 = 1;
pub const ERROR: u32 = 2;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Frame {
    pub tag: u32,
    pub words: Vec<TlU256>,
}

impl Frame {
    pub fn new(tag: u32, words: Vec<TlU256>) -> Self {
        Frame { tag, words }
    }
}

/// A name packed into a word: byte i of the name is byte i of the word.
pub fn name(s: &str) -> TlU256 {
    let b = s.as_bytes();
    assert!(b.len() <= 32, "name longer than 32 bytes: {s}");
    let mut bytes = [0u8; 32];
    bytes[..b.len()].copy_from_slice(b);
    word_from_bytes(&bytes)
}

pub fn unname(w: TlU256) -> String {
    let bytes = word_bytes(w);
    let end = bytes.iter().position(|b| *b == 0).unwrap_or(32);
    String::from_utf8_lossy(&bytes[..end]).into_owned()
}

/// Several words of text (an ERROR message).
pub fn text_words(s: &str) -> Vec<TlU256> {
    s.as_bytes()
        .chunks(32)
        .map(|c| {
            let mut bytes = [0u8; 32];
            bytes[..c.len()].copy_from_slice(c);
            word_from_bytes(&bytes)
        })
        .collect()
}

pub fn word_bytes(w: TlU256) -> [u8; 32] {
    let mut out = [0u8; 32];
    for (i, limb) in w.0.iter().enumerate() {
        out[i * 8..i * 8 + 8].copy_from_slice(&limb.to_le_bytes());
    }
    out
}

pub fn word_from_bytes(b: &[u8; 32]) -> TlU256 {
    let mut limbs = [0u64; 4];
    for (i, l) in limbs.iter_mut().enumerate() {
        *l = u64::from_le_bytes(b[i * 8..i * 8 + 8].try_into().expect("8 bytes"));
    }
    TlU256(limbs)
}

pub fn write_frame(w: &mut impl Write, f: &Frame) -> io::Result<()> {
    let mut buf = Vec::with_capacity(8 + 32 * f.words.len());
    buf.extend_from_slice(&f.tag.to_le_bytes());
    buf.extend_from_slice(&(f.words.len() as u32).to_le_bytes());
    for x in &f.words {
        buf.extend_from_slice(&word_bytes(*x));
    }
    w.write_all(&buf)
}

/// The next frame, or None at a clean end of input.
pub fn read_frame(r: &mut impl Read) -> io::Result<Option<Frame>> {
    let mut head = [0u8; 8];
    match r.read_exact(&mut head) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e),
    }
    let tag = u32::from_le_bytes(head[..4].try_into().expect("4 bytes"));
    let n = u32::from_le_bytes(head[4..].try_into().expect("4 bytes")) as usize;
    let mut words = Vec::with_capacity(n);
    let mut b = [0u8; 32];
    for _ in 0..n {
        r.read_exact(&mut b)?;
        words.push(word_from_bytes(&b));
    }
    Ok(Some(Frame { tag, words }))
}

fn fork_of(n: u64) -> Option<TempoHardfork> {
    match n {
        7 => Some(TempoHardfork::T7),
        15 => Some(TempoHardfork::T15),
        _ => None,
    }
}

fn small(w: TlU256) -> Result<u64, String> {
    if w.0[1] | w.0[2] | w.0[3] != 0 { Err("number above 2^64".into()) } else { Ok(w.0[0]) }
}

/// The reference behind the protocol.
pub struct Server {
    pub prog: Program,
    pub state: Option<(Universe, Reference)>,
    cells: Vec<(u8, TlU256, TlU256)>,
}

impl Server {
    pub fn new(prog: Program) -> Self {
        Server { prog, state: None, cells: Vec::new() }
    }

    pub fn handle(&mut self, req: &Frame) -> Frame {
        match self.serve(req) {
            Ok(f) => f,
            Err(e) => Frame::new(ERROR, text_words(&e)),
        }
    }

    fn res(r: full::Res) -> Frame {
        match r {
            Ok(()) => Frame::new(OK, vec![]),
            Err(e) => Frame::new(REVERT, vec![name(&e)]),
        }
    }

    fn serve(&mut self, req: &Frame) -> Result<Frame, String> {
        let w = &req.words;
        if req.tag == NEW {
            if w.len() != 2 {
                return Err("NEW takes fork, actors".into());
            }
            let fork = fork_of(small(w[0])?).ok_or("fork must be 7 or 15")?;
            let (u, rf) = full::universe(fork, small(w[1])? as usize);
            let mut out = vec![crate::addr_to_tl(u.token)];
            out.extend(u.addrs.iter().map(|a| crate::addr_to_tl(*a)));
            self.state = Some((u, rf));
            self.cells.clear();
            return Ok(Frame::new(OK, out));
        }
        let prog = &self.prog;
        let (u, rf) = self.state.as_mut().ok_or("no token: send NEW first")?;
        match req.tag {
            OP => {
                let op_name = unname(*w.first().ok_or("OP takes a name")?);
                let op = prog.op(&op_name).ok_or_else(|| format!("no op {op_name}"))?;
                if w.len() - 1 != prog.ops[op].params.len() {
                    return Err(format!("{op_name} takes {} args", prog.ops[op].params.len()));
                }
                Ok(Self::res(rf.op(&op_name, &w[1..])))
            }
            CELLS => {
                if !w.is_empty() {
                    if !w.len().is_multiple_of(3) {
                        return Err("CELLS takes (state, k0, k1) triples".into());
                    }
                    let mut cells = Vec::with_capacity(w.len() / 3);
                    for t in w.chunks(3) {
                        let s = unname(t[0]);
                        let i = prog.state(&s).ok_or_else(|| format!("no state {s}"))?;
                        if prog.states[i].ext {
                            return Err(format!("{s} is extern: ask EXTERNS"));
                        }
                        cells.push((i as u8, t[1], t[2]));
                    }
                    self.cells = cells;
                }
                Ok(Frame::new(OK, rf.snapshot(prog, &self.cells)))
            }
            EXTERNS => {
                let mut out = Vec::new();
                for (s, k, v) in rf.externs(prog, u) {
                    out.extend([name(&prog.states[s as usize].name), k, v]);
                }
                Ok(Frame::new(OK, out))
            }
            ENV => {
                if w.len() != 4 {
                    return Err("ENV takes kind, a, b, c".into());
                }
                let e = match unname(w[0]).as_str() {
                    "create" => Env::CreatePolicy { whitelist: small(w[1])? == 1 },
                    "compound" => {
                        Env::CreateCompound { sender: small(w[1])?, recipient: small(w[2])?, mint: small(w[3])? }
                    }
                    "modify" => {
                        let a = full::tl_to_addr(w[2]);
                        let account = u.addrs.iter().position(|x| *x == a).ok_or("account outside the universe")?;
                        Env::Modify { policy: small(w[1])?, account, set: small(w[3])? == 1 }
                    }
                    k => return Err(format!("unknown ENV kind {k}")),
                };
                Ok(Self::res(rf.env(e, &u.addrs, u.policy_admin)))
            }
            REGRANT => {
                rf.regrant_admin(u.addrs[0]);
                Ok(Frame::new(OK, vec![]))
            }
            COUNTER => Ok(Frame::new(OK, vec![TlU256::from_u64(rf.policy_counter())])),
            t => Err(format!("unknown request tag {t}")),
        }
    }
}

fn env_frame(e: Env, u: &Universe) -> Frame {
    let (k, a, b, c) = match e {
        Env::CreatePolicy { whitelist } => ("create", whitelist as u64, 0, 0),
        Env::CreateCompound { sender, recipient, mint } => ("compound", sender, recipient, mint),
        Env::Modify { policy, account, set } => {
            let w = vec![
                name("modify"),
                TlU256::from_u64(policy),
                crate::addr_to_tl(u.addrs[account]),
                TlU256::from_u64(set as u64),
            ];
            return Frame::new(ENV, w);
        }
    };
    Frame::new(ENV, vec![name(k), TlU256::from_u64(a), TlU256::from_u64(b), TlU256::from_u64(c)])
}

/// Record one seed: drive a Server with full.rs's generator for steps steps
/// and write the trace to out. Returns the number of OP requests.
pub fn record(
    prog: &Program,
    fork: TempoHardfork,
    seed: u64,
    steps: usize,
    actors: usize,
    out: &mut impl Write,
) -> io::Result<u64> {
    let mut server = Server::new(prog.clone());
    out.write_all(MAGIC)?;
    let mut ex = |server: &mut Server, req: Frame| -> io::Result<Frame> {
        let rep = server.handle(&req);
        write_frame(out, &req)?;
        write_frame(out, &rep)?;
        assert_ne!(rep.tag, ERROR, "server error: {:?}", rep.words.iter().map(|w| unname(*w)).collect::<String>());
        Ok(rep)
    };
    let fork_n = if fork == TempoHardfork::T7 { 7 } else { 15 };
    ex(&mut server, Frame::new(NEW, vec![TlU256::from_u64(fork_n), TlU256::from_u64(actors as u64)]))?;
    let (u, _) = server.state.as_ref().expect("token");
    let cells = full::cell_list(prog, u);
    let mut list = Vec::with_capacity(cells.len() * 3);
    for c in &cells {
        list.extend([name(&prog.states[c.0 as usize].name), c.1, c.2]);
    }
    let mut values = ex(&mut server, Frame::new(CELLS, list))?.words;
    let mut rng = crate::Rng(seed);
    let mut ops = 0;
    for step in 0..steps {
        if step % 512 == 511 {
            ex(&mut server, Frame::new(REGRANT, vec![]))?;
            values = ex(&mut server, Frame::new(CELLS, vec![]))?.words;
        }
        let counter = ex(&mut server, Frame::new(COUNTER, vec![]))?.words[0].0[0];
        let (u, rf) = server.state.as_ref().expect("token");
        let view = full::View { prog, cells: &cells, values: &values };
        let s = full::gen_step(&mut rng, prog, u, &view, counter, &rf.simple);
        match s {
            Step::Env(e) => {
                let f = env_frame(e, u);
                ex(&mut server, f)?;
            }
            Step::Op { op, args } => {
                ex(&mut server, Frame::new(EXTERNS, vec![]))?;
                let mut w = vec![name(&prog.ops[op].name)];
                w.extend(args);
                ex(&mut server, Frame::new(OP, w))?;
                ops += 1;
            }
        }
        values = ex(&mut server, Frame::new(CELLS, vec![]))?.words;
    }
    Ok(ops)
}

#[derive(Clone, Debug, Default)]
pub struct Replay {
    pub ops: u64,
    pub matched: u64,
    /// (step, op, what): outcome or cell mismatches.
    pub divergences: Vec<(u64, String, String)>,
}

/// Replay a trace through tl's interpreter by PROTOCOL.md's rules.
pub fn replay(prog: &Program, trace: &mut impl Read) -> Result<Replay, String> {
    let mut magic = [0u8; 8];
    trace.read_exact(&mut magic).map_err(|e| e.to_string())?;
    if &magic != MAGIC {
        return Err("not a TLORTRC1 trace".into());
    }
    let mut interp = tempolang::interp::Interp::new(prog);
    let mut cells: Vec<(u8, TlU256, TlU256)> = Vec::new();
    let mut out = Replay::default();
    // The last OP and its result, awaiting the CELLS after it.
    let mut pending: Option<(String, bool)> = None;
    while let Some(req) = read_frame(trace).map_err(|e| e.to_string())? {
        let rep = read_frame(trace).map_err(|e| e.to_string())?.ok_or("request without reply")?;
        match req.tag {
            CELLS => {
                if !req.words.is_empty() {
                    cells = req
                        .words
                        .chunks(3)
                        .map(|t| {
                            let s = unname(t[0]);
                            prog.state(&s).map(|i| (i as u8, t[1], t[2])).ok_or(format!("no state {s}"))
                        })
                        .collect::<Result<_, _>>()?;
                }
                if rep.words.len() != cells.len() {
                    return Err("CELLS reply length".into());
                }
                let mut bad = Vec::new();
                for (c, v) in cells.iter().zip(&rep.words) {
                    let k = Key { state: c.0, k0: c.1, k1: c.2 };
                    if pending.is_some() && interp.state.get(&k) != *v {
                        bad.push(format!(
                            "{}[{}][{}] tl={} ref={}",
                            prog.states[c.0 as usize].name,
                            c.1,
                            c.2,
                            interp.state.get(&k),
                            v
                        ));
                    }
                    interp.state.put(k, *v);
                }
                if let Some((op, outcome_ok)) = pending.take() {
                    out.ops += 1;
                    if bad.is_empty() && outcome_ok {
                        out.matched += 1;
                    } else if !bad.is_empty() {
                        out.divergences.push((out.ops, op, bad.join("; ")));
                    }
                }
            }
            EXTERNS => {
                for t in rep.words.chunks(3) {
                    let s = unname(t[0]);
                    let i = prog.state(&s).ok_or(format!("no extern {s}"))? as u8;
                    interp.state.put(Key { state: i, k0: t[1], k1: TlU256::ZERO }, t[2]);
                }
            }
            OP => {
                let op_name = unname(req.words[0]);
                let op = prog.op(&op_name).ok_or(format!("no op {op_name}"))?;
                let got = match interp.call(op, &req.words[1..]) {
                    tempolang::interp::Outcome::Ok => None,
                    tempolang::interp::Outcome::Revert(e) => Some(e.to_string()),
                    tempolang::interp::Outcome::Fault(f) => Some(format!("Fault({f})")),
                };
                let want = if rep.tag == OK { None } else { Some(unname(rep.words[0])) };
                let same = got == want;
                if !same {
                    out.divergences.push((out.ops + 1, op_name.clone(), format!("outcome tl={got:?} ref={want:?}")));
                }
                pending = Some((op_name, same));
            }
            _ => {}
        }
    }
    Ok(out)
}
