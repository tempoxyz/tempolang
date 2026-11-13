//! Lexer and parser for .tl files.
//!
//! program  := "ledger" ident ";" item*
//! item     := ("state" | "extern") ident ":" type ";"
//!           | "const" ident ":" ("bytes32" | "u64" | "u256" | "address") "=" number ";"
//!           | "guard" ident ":" cond "before" ident ("," ident)* ";"
//!           | "invariant" ident ":" (sum "==" ident | ident "==" sum | cond) ";"
//!           | "op" ident "(" [param ("," param)*] ")" clause* block
//! clause   := "modifies" loc ("," loc)* ";"
//!           | "ensures" cond ["when" cond] ";"   (spec terms may use old(expr))
//! loc      := ident ["[" ident "]" ["[" ident "]"]]   (a bare map: any entry)
//! type     := ["map" "[" keyty "]" ["[" keyty "]"]] ("u256" | "bool" | "bytes32")
//!           | "address"                               (an address scalar)
//! keyty    := "address" | "bytes32" | "u64"
//! param    := ident ":" ("address" | "u256" | "u64" | "bytes32")
//! block    := "{" stmt* "}"
//! stmt     := "require" cond "else" ident ";"
//!           | "let" ident "=" expr ";"
//!           | lvalue ("=" | "+=" | "-=") expr ";"      (a bool takes only "=" true/false,
//!                                                       a bytes32 or address cell only "=" a
//!                                                       param, const or scalar cell of its type)
//!           | "if" cond block ["else" (block | if-stmt)]
//! cond     := atom ("&&" atom)*
//! atom     := expr cmp expr          (or two address parameters with == / !=)
//!           | ["!"] boolref          (a bool state cell: x == 1, or x == 0 with "!")
//! expr     := term (("+" | "-") term)*
//! term     := number | "max_u256" | "max_u128" | "(" expr ")" | ident ["[" key "]" ["[" key "]"]]
//!           | "old" "(" expr ")"                  (ensures clauses only)
//! key      := ident | ident "[" ident "]"     (a param or const of the key type, or a
//!                                              bytes32 cell such as role_admins[role])

// A Diag is a cold, one-off error value: not worth boxing.
#![allow(clippy::result_large_err)]

use crate::ast::*;
use crate::diag::{Diag, Kind};
use crate::num::U256;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tag {
    Ident,
    Number,
    LParen,
    RParen,
    LBrace,
    RBrace,
    LBracket,
    RBracket,
    Colon,
    Semicolon,
    Comma,
    Assign,
    PlusAssign,
    MinusAssign,
    Plus,
    Minus,
    Eq,
    Ne,
    Le,
    Lt,
    Ge,
    Gt,
    AndAnd,
    Bang,
    Eof,
}

impl Tag {
    fn name(self) -> &'static str {
        match self {
            Tag::Ident => "identifier",
            Tag::Number => "number",
            Tag::LParen => "'('",
            Tag::RParen => "')'",
            Tag::LBrace => "'{'",
            Tag::RBrace => "'}'",
            Tag::LBracket => "'['",
            Tag::RBracket => "']'",
            Tag::Colon => "':'",
            Tag::Semicolon => "';'",
            Tag::Comma => "','",
            Tag::Assign => "'='",
            Tag::PlusAssign => "'+='",
            Tag::MinusAssign => "'-='",
            Tag::Plus => "'+'",
            Tag::Minus => "'-'",
            Tag::Eq => "'=='",
            Tag::Ne => "'!='",
            Tag::Le => "'<='",
            Tag::Lt => "'<'",
            Tag::Ge => "'>='",
            Tag::Gt => "'>'",
            Tag::AndAnd => "'&&'",
            Tag::Bang => "'!'",
            Tag::Eof => "end of file",
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Token {
    pub tag: Tag,
    pub start: usize,
    pub end: usize,
    pub line: u32,
}

/// Checker bounds: they keep the checker's work small and bounded.
pub const MAX_STATES: usize = 32;
pub const MAX_PARAMS: usize = 8;
pub const MAX_LOCALS: usize = 8;
pub const MAX_CONSTS: usize = 16;
/// Constants and state cells one operation may use as map keys.
pub const MAX_TERMS: usize = 8;

/// tl's own words.
const RESERVED: &[&str] = &[
    "ledger",
    "state",
    "map",
    "address",
    "u256",
    "invariant",
    "require",
    "else",
    "let",
    "if",
    "op",
    "sum",
    "max_u256",
    "max_u128",
    "true",
    "false",
    "modifies",
    "ensures",
    "old",
    "bool",
    "extern",
    "guard",
    "u64",
    "bytes32",
    "const",
];

pub fn lex(src: &str) -> Result<Vec<Token>, Diag> {
    let b = src.as_bytes();
    let mut toks = Vec::new();
    let mut i = 0usize;
    let mut line = 1u32;
    loop {
        while i < b.len() {
            let c = b[i];
            if c == b'\n' {
                line += 1;
                i += 1;
            } else if c == b' ' || c == b'\t' || c == b'\r' {
                i += 1;
            } else if c == b'/' && i + 1 < b.len() && b[i + 1] == b'/' {
                while i < b.len() && b[i] != b'\n' {
                    i += 1;
                }
            } else {
                break;
            }
        }
        if i >= b.len() {
            toks.push(Token { tag: Tag::Eof, start: i, end: i, line });
            return Ok(toks);
        }
        let start = i;
        let c = b[i];
        let tag;
        if c.is_ascii_alphabetic() || c == b'_' {
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            tag = Tag::Ident;
        } else if c.is_ascii_digit() {
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            tag = Tag::Number;
        } else {
            // Bytes, not str: a slice inside a multi-byte character must
            // reach the unexpected-character diagnostic, not panic.
            let two: &[u8] = if i + 1 < b.len() { &b[i..i + 2] } else { &[] };
            let pairs: [(&[u8], Tag); 7] = [
                (b"+=", Tag::PlusAssign),
                (b"-=", Tag::MinusAssign),
                (b"==", Tag::Eq),
                (b"!=", Tag::Ne),
                (b"<=", Tag::Le),
                (b">=", Tag::Ge),
                (b"&&", Tag::AndAnd),
            ];
            if let Some((_, t)) = pairs.iter().find(|(s, _)| *s == two) {
                tag = *t;
                i += 2;
            } else {
                tag = match c {
                    b'(' => Tag::LParen,
                    b')' => Tag::RParen,
                    b'{' => Tag::LBrace,
                    b'}' => Tag::RBrace,
                    b'[' => Tag::LBracket,
                    b']' => Tag::RBracket,
                    b':' => Tag::Colon,
                    b';' => Tag::Semicolon,
                    b',' => Tag::Comma,
                    b'=' => Tag::Assign,
                    b'+' => Tag::Plus,
                    b'-' => Tag::Minus,
                    b'<' => Tag::Lt,
                    b'>' => Tag::Gt,
                    b'!' => Tag::Bang,
                    _ => {
                        let ch = src[i..].chars().next().unwrap();
                        return Err(Diag::new(Kind::Syntax, line, format!("unexpected character '{ch}'")));
                    }
                };
                i += 1;
            }
        }
        toks.push(Token { tag, start, end: i, line });
    }
}

struct Parser<'s> {
    src: &'s str,
    toks: Vec<Token>,
    pos: usize,
    states: Vec<State>,
    consts: Vec<Const>,
    invariants: Vec<Invariant>,
    guards: Vec<Guard>,
    /// Token position of each guard's condition, parsed again per operation.
    guard_at: Vec<usize>,
    ops: Vec<Op>,
    exprs: Vec<Expr>,
    params: Vec<Param>,
    locals: Vec<String>,
    /// The current operation's key terms (constants and cells).
    terms: Vec<KeyRef>,
    in_op: bool,
    spec_exprs: Vec<SpecExpr>,
    /// Parsing an ensures clause: expressions go to spec_exprs.
    in_spec: bool,
    /// Nesting depth of old(...).
    old_depth: u32,
}

type R<T> = Result<T, Diag>;

impl<'s> Parser<'s> {
    fn peek(&self) -> Token {
        self.toks[self.pos]
    }

    fn peek_at(&self, n: usize) -> Token {
        self.toks[(self.pos + n).min(self.toks.len() - 1)]
    }

    fn text(&self, t: Token) -> &'s str {
        &self.src[t.start..t.end]
    }

    fn fail<T>(&self, kind: Kind, line: u32, msg: String) -> R<T> {
        Err(Diag::new(kind, line, msg))
    }

    fn expect(&mut self, tag: Tag) -> R<Token> {
        let t = self.peek();
        if t.tag != tag {
            return self.fail(Kind::Syntax, t.line, format!("expected {}, found '{}'", tag.name(), self.text(t)));
        }
        self.pos += 1;
        Ok(t)
    }

    fn is_word(&self, t: Token, w: &str) -> bool {
        t.tag == Tag::Ident && self.text(t) == w
    }

    fn expect_word(&mut self, w: &str) -> R<Token> {
        let t = self.peek();
        if !self.is_word(t, w) {
            return self.fail(Kind::Syntax, t.line, format!("expected '{w}', found '{}'", self.text(t)));
        }
        self.pos += 1;
        Ok(t)
    }

    fn new_name(&mut self) -> R<String> {
        let t = self.expect(Tag::Ident)?;
        let name = self.text(t);
        if RESERVED.contains(&name) {
            return self.fail(Kind::Name, t.line, format!("'{name}' is reserved"));
        }
        if self.find_state(name).is_some()
            || self.find_const(name).is_some()
            || self.find_param(name).is_some()
            || self.find_local(name).is_some()
            || self.ops.iter().any(|o| o.name == name)
            || self.invariants.iter().any(|i| i.name == name)
            || self.guards.iter().any(|g| g.name == name)
        {
            return self.fail(Kind::Name, t.line, format!("'{name}' is already declared"));
        }
        Ok(name.to_string())
    }

    fn find_state(&self, name: &str) -> Option<u8> {
        self.states.iter().position(|s| s.name == name).map(|i| i as u8)
    }

    fn find_const(&self, name: &str) -> Option<u8> {
        self.consts.iter().position(|c| c.name == name).map(|i| i as u8)
    }

    fn find_param(&self, name: &str) -> Option<u8> {
        if !self.in_op {
            return None;
        }
        self.params.iter().position(|p| p.name == name).map(|i| i as u8)
    }

    fn find_local(&self, name: &str) -> Option<u8> {
        if !self.in_op {
            return None;
        }
        self.locals.iter().position(|l| l == name).map(|i| i as u8)
    }

    fn add_expr(&mut self, e: Expr) -> ExprId {
        if self.in_spec {
            self.spec_exprs.push(SpecExpr { expr: e, old: self.old_depth > 0 });
            return (self.spec_exprs.len() - 1) as ExprId;
        }
        self.exprs.push(e);
        (self.exprs.len() - 1) as ExprId
    }

    fn program(&mut self) -> R<Program> {
        self.expect_word("ledger")?;
        let t = self.expect(Tag::Ident)?;
        let name = self.text(t).to_string();
        self.expect(Tag::Semicolon)?;
        while self.peek().tag != Tag::Eof {
            let t = self.peek();
            if self.is_word(t, "state") || self.is_word(t, "extern") {
                self.state()?;
            } else if self.is_word(t, "const") {
                self.constant()?;
            } else if self.is_word(t, "guard") {
                self.guard()?;
            } else if self.is_word(t, "invariant") {
                self.invariant()?;
            } else if self.is_word(t, "op") {
                self.op()?;
            } else {
                return self.fail(
                    Kind::Syntax,
                    t.line,
                    format!(
                        "expected 'state', 'extern', 'const', 'guard', 'invariant' or 'op', found '{}'",
                        self.text(t)
                    ),
                );
            }
        }
        self.resolve_guards()?;
        Ok(Program {
            name,
            states: std::mem::take(&mut self.states),
            consts: std::mem::take(&mut self.consts),
            invariants: std::mem::take(&mut self.invariants),
            guards: std::mem::take(&mut self.guards),
            ops: std::mem::take(&mut self.ops),
            exprs: std::mem::take(&mut self.exprs),
            spec_exprs: std::mem::take(&mut self.spec_exprs),
        })
    }

    fn state(&mut self) -> R<()> {
        let kw = self.peek();
        let ext = self.is_word(kw, "extern");
        self.pos += 1;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let mut kind = StateKind::Scalar;
        let mut keys = [Ty::U256; 2];
        if self.is_word(self.peek(), "map") {
            self.pos += 1;
            keys[0] = self.key_type()?;
            kind = StateKind::Map1;
            if self.peek().tag == Tag::LBracket {
                keys[1] = self.key_type()?;
                kind = StateKind::Map2;
            }
        }
        let vt = self.peek();
        let boolean = self.is_word(vt, "bool");
        let bytes32 = self.is_word(vt, "bytes32");
        let addr = self.is_word(vt, "address");
        if addr && kind == StateKind::Map2 {
            // An address cell is read only whole or as a key, through one key.
            return self.fail(
                Kind::Type,
                vt.line,
                format!("'{name}': an address state is a scalar or a map[k] address"),
            );
        }
        if boolean || bytes32 || addr {
            self.pos += 1;
        } else {
            self.expect_word("u256")?;
        }
        self.expect(Tag::Semicolon)?;
        if bytes32 && (kind == StateKind::Map2 || (kind == StateKind::Map1 && keys[0] == Ty::Address)) {
            // tl reads a bytes32 cell only as a key, keyed by one bytes32 or
            // u64 parameter; an address-keyed one would need address cells.
            return self.fail(
                Kind::Type,
                vt.line,
                format!("'{name}': a bytes32 state is a scalar or a map[bytes32|u64] bytes32"),
            );
        }
        if self.states.len() >= MAX_STATES {
            return self.fail(Kind::Limit, kw.line, format!("more than {MAX_STATES} state variables"));
        }
        self.states.push(State { name, kind, line: kw.line, boolean, ext, keys, bytes32, addr });
        Ok(())
    }

    /// "[" keyty "]"
    fn key_type(&mut self) -> R<Ty> {
        self.expect(Tag::LBracket)?;
        let t = self.expect(Tag::Ident)?;
        let ty = match self.text(t) {
            "address" => Ty::Address,
            "bytes32" => Ty::Bytes32,
            "u64" => Ty::U64,
            other => {
                return self.fail(
                    Kind::Syntax,
                    t.line,
                    format!("expected a key type ('address', 'bytes32' or 'u64'), found '{other}'"),
                );
            }
        };
        self.expect(Tag::RBracket)?;
        Ok(ty)
    }

    /// const NAME: ty = number;
    fn constant(&mut self) -> R<()> {
        let kw = self.expect_word("const")?;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let tt = self.expect(Tag::Ident)?;
        let ty = match self.text(tt) {
            "bytes32" => Ty::Bytes32,
            "u64" => Ty::U64,
            "u256" => Ty::U256,
            "address" => Ty::Address,
            other => {
                return self.fail(
                    Kind::Syntax,
                    tt.line,
                    format!("expected 'bytes32', 'u64', 'u256' or 'address', found '{other}'"),
                );
            }
        };
        self.expect(Tag::Assign)?;
        let vt = self.expect(Tag::Number)?;
        let Some(value) = U256::parse(self.text(vt)) else {
            return self.fail(Kind::Syntax, vt.line, format!("bad u256 literal '{}'", self.text(vt)));
        };
        if ty == Ty::U64 && value > U256::from_u64(u64::MAX) {
            return self.fail(Kind::Type, vt.line, format!("const '{name}': {} does not fit in u64", self.text(vt)));
        }
        if ty == Ty::Address && value > U256::MAX_ADDRESS {
            return self.fail(Kind::Type, vt.line, format!("const '{name}': {} is not an address", self.text(vt)));
        }
        self.expect(Tag::Semicolon)?;
        if self.consts.len() >= MAX_CONSTS {
            return self.fail(Kind::Limit, kw.line, format!("more than {MAX_CONSTS} constants"));
        }
        self.consts.push(Const { name, ty, value, line: kw.line });
        Ok(())
    }

    /// guard name: cond before s1, s2;  The condition is skipped here and
    /// parsed once per operation that writes a guarded state. 'before' is not
    /// reserved (programs use it as a name), so a guard's condition ends at
    /// its first 'before' and cannot name anything called before.
    fn guard(&mut self) -> R<()> {
        let kw = self.expect_word("guard")?;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let at = self.pos;
        let start = self.peek().start;
        while !self.is_word(self.peek(), "before") {
            let t = self.peek();
            if t.tag == Tag::Eof || t.tag == Tag::Semicolon {
                return self.fail(Kind::Syntax, t.line, format!("guard '{name}': expected 'before'"));
            }
            self.pos += 1;
        }
        let text = self.src[start..self.peek().start].trim_end().to_string();
        self.pos += 1;
        let mut states = Vec::new();
        loop {
            let t = self.expect(Tag::Ident)?;
            let n = self.text(t);
            let Some(st) = self.find_state(n) else {
                return self.fail(Kind::Name, t.line, format!("guard '{name}': unknown state '{n}'"));
            };
            if self.states[st as usize].ext {
                return self.fail(Kind::Type, t.line, format!("guard '{name}': extern '{n}' is never written"));
            }
            states.push(st);
            if self.peek().tag != Tag::Comma {
                break;
            }
            self.pos += 1;
        }
        self.expect(Tag::Semicolon)?;
        self.guards.push(Guard { name, line: kw.line, text, states });
        self.guard_at.push(at);
        Ok(())
    }

    /// Give each operation an instance of every guard whose states it writes,
    /// with the guard's condition read against the operation's parameters.
    fn resolve_guards(&mut self) -> R<()> {
        let end = self.pos;
        for oi in 0..self.ops.len() {
            let mut written = Vec::new();
            writes(&self.ops[oi].body, &mut written);
            for gi in 0..self.guards.len() {
                if !self.guards[gi].states.iter().any(|s| written.contains(s)) {
                    continue;
                }
                self.params = self.ops[oi].params.clone();
                self.locals = Vec::new();
                self.terms = std::mem::take(&mut self.ops[oi].terms);
                self.in_op = true;
                self.pos = self.guard_at[gi];
                let cond = self.cond().map_err(|mut d| {
                    d.message = format!(
                        "guard '{}' in op '{}' (which writes a guarded state): {}",
                        self.guards[gi].name, self.ops[oi].name, d.message
                    );
                    d
                });
                self.in_op = false;
                self.ops[oi].terms = std::mem::take(&mut self.terms);
                let cond = cond?;
                self.ops[oi].guards.push(OpGuard { guard: gi as u8, cond });
            }
        }
        self.params = Vec::new();
        self.pos = end;
        Ok(())
    }

    fn invariant(&mut self) -> R<()> {
        let kw = self.expect_word("invariant")?;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let start = self.peek().start;
        let exact_sum_first = self.is_word(self.peek(), "sum")
            && self.peek_at(4).tag == Tag::Eq
            && self.peek_at(5).tag == Tag::Ident
            && self.peek_at(6).tag == Tag::Semicolon;
        let kind = if exact_sum_first {
            let m = self.sum()?;
            self.expect(Tag::Eq)?;
            InvKind::Conserve { map: m, scalar: self.scalar_name()? }
        } else if self.peek().tag == Tag::Ident
            && self.peek_at(1).tag == Tag::Eq
            && self.is_word(self.peek_at(2), "sum")
            && self.peek_at(6).tag == Tag::Semicolon
        {
            let s = self.scalar_name()?;
            self.expect(Tag::Eq)?;
            InvKind::Conserve { map: self.sum()?, scalar: s }
        } else {
            let cond = self.cond()?;
            for a in &cond {
                if let Atom::Cmp { op: CmpOp::Ne, .. } = a {
                    return self.fail(
                        Kind::Syntax,
                        kw.line,
                        format!("invariant '{name}': != is not a linear invariant"),
                    );
                }
            }
            InvKind::Scalar(cond)
        };
        let end = self.expect(Tag::Semicolon)?;
        let text = self.src[start..end.start].trim_end().to_string();
        self.invariants.push(Invariant { name, line: kw.line, text, kind });
        Ok(())
    }

    fn sum(&mut self) -> R<u8> {
        self.expect_word("sum")?;
        self.expect(Tag::LParen)?;
        let t = self.expect(Tag::Ident)?;
        self.expect(Tag::RParen)?;
        let n = self.text(t);
        let Some(idx) = self.find_state(n) else {
            return self.fail(Kind::Name, t.line, format!("unknown state '{n}'"));
        };
        if self.states[idx as usize].kind == StateKind::Scalar {
            return self.fail(Kind::Type, t.line, format!("sum() needs a map, '{n}' is a scalar"));
        }
        if self.states[idx as usize].boolean {
            return self.fail(Kind::Type, t.line, format!("sum() needs a u256 map, '{n}' is bool"));
        }
        Ok(idx)
    }

    fn scalar_name(&mut self) -> R<u8> {
        let t = self.expect(Tag::Ident)?;
        let n = self.text(t);
        let Some(idx) = self.find_state(n) else {
            return self.fail(Kind::Name, t.line, format!("unknown state '{n}'"));
        };
        if self.states[idx as usize].kind != StateKind::Scalar || self.states[idx as usize].boolean {
            return self.fail(Kind::Type, t.line, format!("'{n}' is not a u256 scalar"));
        }
        Ok(idx)
    }

    fn op(&mut self) -> R<()> {
        let kw = self.expect_word("op")?;
        let name = self.new_name()?;
        self.params = Vec::new();
        self.locals = Vec::new();
        self.terms = Vec::new();
        self.in_op = true;
        let r = self.op_rest(name, kw.line);
        self.in_op = false;
        r
    }

    fn op_rest(&mut self, name: String, line: u32) -> R<()> {
        self.expect(Tag::LParen)?;
        while self.peek().tag != Tag::RParen {
            if !self.params.is_empty() {
                self.expect(Tag::Comma)?;
            }
            let pname = self.new_name()?;
            self.expect(Tag::Colon)?;
            let tt = self.peek();
            let ty = match self.text(tt) {
                "address" => Ty::Address,
                "u256" => Ty::U256,
                "u64" => Ty::U64,
                "bytes32" => Ty::Bytes32,
                other => {
                    return self.fail(
                        Kind::Syntax,
                        tt.line,
                        format!("expected 'address', 'u256', 'u64' or 'bytes32', found '{other}'"),
                    );
                }
            };
            self.pos += 1;
            if self.params.len() >= MAX_PARAMS {
                return self.fail(Kind::Limit, tt.line, format!("op '{name}': more than {MAX_PARAMS} parameters"));
            }
            self.params.push(Param { name: pname, ty });
        }
        self.expect(Tag::RParen)?;
        let mut modifies: Option<Vec<Loc>> = None;
        let mut modifies_line = 0;
        let mut ensures = Vec::new();
        loop {
            let t = self.peek();
            if self.is_word(t, "modifies") {
                self.pos += 1;
                if modifies.is_none() {
                    modifies_line = t.line;
                }
                let locs = modifies.get_or_insert_with(Vec::new);
                loop {
                    let lt = self.expect(Tag::Ident)?;
                    let n = self.text(lt);
                    let Some(st) = self.find_state(n) else {
                        return self.fail(Kind::Name, lt.line, format!("unknown state '{n}'"));
                    };
                    let loc = if self.states[st as usize].kind != StateKind::Scalar && self.peek().tag == Tag::LBracket
                    {
                        let m = self.map_keys(st)?;
                        Loc { state: st, k0: m.k0, k1: m.k1 }
                    } else {
                        Loc { state: st, k0: KeyRef::None, k1: KeyRef::None }
                    };
                    locs.push(loc);
                    if self.peek().tag != Tag::Comma {
                        break;
                    }
                    self.pos += 1;
                }
                self.expect(Tag::Semicolon)?;
            } else if self.is_word(t, "ensures") {
                self.pos += 1;
                self.in_spec = true;
                let r = self.ensures_rest(t);
                self.in_spec = false;
                self.old_depth = 0;
                ensures.push(r?);
            } else {
                break;
            }
        }
        let body = self.block()?;
        self.ops.push(Op {
            name,
            line,
            params: std::mem::take(&mut self.params),
            locals: std::mem::take(&mut self.locals),
            body,
            modifies,
            ensures,
            modifies_line,
            guards: Vec::new(),
            terms: std::mem::take(&mut self.terms),
        });
        Ok(())
    }

    fn ensures_rest(&mut self, kw: Token) -> R<Ensures> {
        let start = self.peek().start;
        let goal = self.cond()?;
        let mut guard = Vec::new();
        if self.is_word(self.peek(), "when") {
            self.pos += 1;
            guard = self.cond()?;
        }
        let end = self.expect(Tag::Semicolon)?;
        let text = self.src[start..end.start].trim_end().to_string();
        Ok(Ensures { line: kw.line, text, goal, guard })
    }

    fn block(&mut self) -> R<Vec<Stmt>> {
        self.expect(Tag::LBrace)?;
        let mut stmts = Vec::new();
        while self.peek().tag != Tag::RBrace {
            stmts.push(self.stmt()?);
        }
        self.expect(Tag::RBrace)?;
        Ok(stmts)
    }

    fn stmt(&mut self) -> R<Stmt> {
        let first = self.peek();
        if self.is_word(first, "require") {
            self.pos += 1;
            let cond = self.cond()?;
            self.expect_word("else")?;
            let et = self.expect(Tag::Ident)?;
            let err = self.text(et).to_string();
            let semi = self.expect(Tag::Semicolon)?;
            return Ok(Stmt {
                line: first.line,
                text: self.src[first.start..semi.end].to_string(),
                kind: StmtKind::Require { cond, err },
            });
        }
        if self.is_word(first, "let") {
            self.pos += 1;
            let name = self.new_name()?;
            self.expect(Tag::Assign)?;
            let e = self.expr()?;
            let semi = self.expect(Tag::Semicolon)?;
            if self.locals.len() >= MAX_LOCALS {
                return self.fail(Kind::Limit, first.line, format!("more than {MAX_LOCALS} let bindings"));
            }
            self.locals.push(name);
            return Ok(Stmt {
                line: first.line,
                text: self.src[first.start..semi.end].to_string(),
                kind: StmtKind::Let { local: (self.locals.len() - 1) as u8, expr: e },
            });
        }
        if self.is_word(first, "if") {
            self.pos += 1;
            let cond = self.cond()?;
            let head_end = self.peek().start;
            let then = self.block()?;
            let mut else_ = Vec::new();
            if self.is_word(self.peek(), "else") {
                self.pos += 1;
                if self.is_word(self.peek(), "if") {
                    else_.push(self.stmt()?);
                } else {
                    else_ = self.block()?;
                }
            }
            return Ok(Stmt {
                line: first.line,
                text: self.src[first.start..head_end].trim_end().to_string(),
                kind: StmtKind::If { cond, then, else_ },
            });
        }
        // Assignment.
        let tt = self.expect(Tag::Ident)?;
        let tname = self.text(tt);
        let Some(st) = self.find_state(tname) else {
            if self.find_local(tname).is_some() || self.find_param(tname).is_some() {
                return self.fail(Kind::Type, tt.line, format!("cannot assign to '{tname}': only state is mutable"));
            }
            return self.fail(Kind::Name, tt.line, format!("unknown state '{tname}'"));
        };
        if self.states[st as usize].ext {
            return self.fail(Kind::Type, tt.line, format!("cannot assign to extern '{tname}': it is read-only"));
        }
        let target = match self.states[st as usize].kind {
            StateKind::Scalar => LValue::Scalar(st),
            _ => LValue::Map(self.map_keys(st)?),
        };
        let ot = self.peek();
        let op = match ot.tag {
            Tag::Assign => AssignOp::Set,
            Tag::PlusAssign => AssignOp::Add,
            Tag::MinusAssign => AssignOp::Sub,
            _ => return self.fail(Kind::Syntax, ot.line, format!("expected =, += or -=, found '{}'", self.text(ot))),
        };
        self.pos += 1;
        let e = if self.states[st as usize].boolean {
            let vt = self.peek();
            if op != AssignOp::Set || !(self.is_word(vt, "true") || self.is_word(vt, "false")) {
                return self.fail(Kind::Type, vt.line, format!("bool '{tname}' takes only '= true' or '= false'"));
            }
            self.pos += 1;
            let v = if self.is_word(vt, "true") { U256::ONE } else { U256::ZERO };
            self.add_expr(Expr::Lit(v))
        } else if let Some(ty) = self.states[st as usize].opaque() {
            self.opaque_value(tname, ty, op)?
        } else {
            self.expr()?
        };
        let semi = self.expect(Tag::Semicolon)?;
        Ok(Stmt {
            line: first.line,
            text: self.src[first.start..semi.end].to_string(),
            kind: StmtKind::Assign { target, op, expr: e },
        })
    }

    /// The right side of x = ... for an opaque (bytes32 or address) x: a
    /// parameter, constant or scalar cell of the same type, copied whole.
    fn opaque_value(&mut self, tname: &str, ty: Ty, op: AssignOp) -> R<ExprId> {
        let vt = self.peek();
        let fail = |p: &Self| {
            p.fail(
                Kind::Type,
                vt.line,
                format!("{} '{tname}' takes only '=' a {} parameter, constant or cell", ty.name(), ty.name()),
            )
        };
        if op != AssignOp::Set || vt.tag != Tag::Ident {
            return fail(self);
        }
        let n = self.text(vt);
        if let Some(p) = self.find_param(n) {
            if self.params[p as usize].ty != ty {
                return fail(self);
            }
            self.pos += 1;
            return Ok(self.add_expr(Expr::Param(p)));
        }
        if let Some(c) = self.find_const(n) {
            if self.consts[c as usize].ty != ty {
                return fail(self);
            }
            self.pos += 1;
            let v = self.consts[c as usize].value;
            return Ok(self.add_expr(Expr::Lit(v)));
        }
        if self.find_local(n).is_none()
            && let Some(st) = self.find_state(n)
        {
            let s = &self.states[st as usize];
            if s.opaque() != Some(ty) || s.kind == StateKind::Map2 {
                return fail(self);
            }
            self.pos += 1;
            if s.kind == StateKind::Map1 {
                // A map cell of the same type, copied whole: hop[t] = quote_token[t].
                let m = self.map_keys(st)?;
                return Ok(self.add_expr(Expr::Map(m)));
            }
            return Ok(self.add_expr(Expr::Scalar(st)));
        }
        fail(self)
    }

    fn map_keys(&mut self, st: u8) -> R<MapRef> {
        let s = &self.states[st as usize];
        let (kind, keys) = (s.kind, s.keys);
        let k0 = self.key(keys[0])?;
        let k1 = if kind == StateKind::Map2 { self.key(keys[1])? } else { KeyRef::None };
        Ok(MapRef { state: st, k0, k1 })
    }

    /// "[" key "]" for a key of type ty.
    fn key(&mut self, ty: Ty) -> R<KeyRef> {
        self.expect(Tag::LBracket)?;
        let t = self.expect(Tag::Ident)?;
        let n = self.text(t);
        let k = if self.peek().tag == Tag::LBracket {
            // A state cell read as a key: state[param].
            let Some(st) = self.find_state(n) else {
                return self.fail(Kind::Name, t.line, format!("unknown state '{n}' in a map key"));
            };
            let s = &self.states[st as usize];
            let fits = (s.bytes32 && ty == Ty::Bytes32) || (s.addr && ty == Ty::Address);
            if !fits || s.kind != StateKind::Map1 {
                return self.fail(
                    Kind::Type,
                    t.line,
                    format!("map key '{n}[..]' must be a cell of a map[..] {}, keying a {}", ty.name(), ty.name()),
                );
            }
            let inner = s.keys[0];
            self.expect(Tag::LBracket)?;
            let pt = self.expect(Tag::Ident)?;
            self.expect(Tag::RBracket)?;
            let pn = self.text(pt);
            let Some(p) = self.find_param(pn) else {
                return self.fail(Kind::Name, pt.line, format!("key '{pn}' of '{n}' must be a parameter"));
            };
            if self.params[p as usize].ty != inner {
                return self.fail(Kind::Type, pt.line, format!("key '{pn}' of '{n}' must be a {}", inner.name()));
            }
            KeyRef::Cell { state: st, key: p }
        } else if let Some(p) = self.find_param(n) {
            if self.params[p as usize].ty != ty {
                return self.fail(Kind::Type, t.line, format!("map key '{n}' must be a {}", ty.name()));
            }
            KeyRef::Param(p)
        } else if let Some(c) = self.find_const(n) {
            if self.consts[c as usize].ty != ty {
                return self.fail(Kind::Type, t.line, format!("map key '{n}' must be a {}", ty.name()));
            }
            KeyRef::Const(c)
        } else {
            return self.fail(
                Kind::Name,
                t.line,
                format!("map key '{n}' must be a {} parameter, constant or bytes32 cell", ty.name()),
            );
        };
        self.expect(Tag::RBracket)?;
        if !matches!(k, KeyRef::Param(_)) && !self.terms.contains(&k) {
            if self.terms.len() >= MAX_TERMS {
                return self.fail(Kind::Limit, t.line, format!("more than {MAX_TERMS} constant or cell keys in an op"));
            }
            self.terms.push(k);
        }
        Ok(k)
    }

    fn cond(&mut self) -> R<Cond> {
        let mut atoms = Vec::new();
        loop {
            atoms.push(self.atom()?);
            if self.peek().tag != Tag::AndAnd {
                break;
            }
            self.pos += 1;
        }
        Ok(atoms)
    }

    fn address_param(&self, t: Token) -> Option<u8> {
        if t.tag != Tag::Ident {
            return None;
        }
        let idx = self.find_param(self.text(t))?;
        if self.params[idx as usize].ty != Ty::Address {
            return None;
        }
        Some(idx)
    }

    fn atom(&mut self) -> R<Atom> {
        if let Some(a) = self.address_param(self.peek()) {
            let ot = self.peek_at(1);
            if ot.tag != Tag::Eq && ot.tag != Tag::Ne {
                return self.fail(Kind::Type, ot.line, "addresses compare only with == or !=".into());
            }
            let bt = self.peek_at(2);
            let Some(b) = self.address_param(bt) else {
                return self.fail(Kind::Type, bt.line, format!("'{}' is not an address parameter", self.text(bt)));
            };
            self.pos += 3;
            return Ok(Atom::Addr { eq: ot.tag == Tag::Eq, a, b });
        }
        // A bool cell, read as cell == 1 (or == 0 under '!').
        let neg = self.peek().tag == Tag::Bang;
        let bt = if neg { self.peek_at(1) } else { self.peek() };
        if let Some(st) = self.bool_state(bt) {
            self.pos += if neg { 2 } else { 1 };
            let cell = if self.states[st as usize].kind == StateKind::Scalar {
                Expr::Scalar(st)
            } else {
                if !self.in_op {
                    return self.fail(Kind::Type, bt.line, "a bool map outside an operation".into());
                }
                Expr::Map(self.map_keys(st)?)
            };
            let l = self.add_expr(cell);
            let r = self.add_expr(Expr::Lit(if neg { U256::ZERO } else { U256::ONE }));
            return Ok(Atom::Cmp { op: CmpOp::Eq, l, r });
        }
        if neg {
            return self.fail(Kind::Type, bt.line, format!("'!' needs a bool state, found '{}'", self.text(bt)));
        }
        let l = self.expr()?;
        let ot = self.peek();
        let op = match ot.tag {
            Tag::Le => CmpOp::Le,
            Tag::Lt => CmpOp::Lt,
            Tag::Ge => CmpOp::Ge,
            Tag::Gt => CmpOp::Gt,
            Tag::Eq => CmpOp::Eq,
            Tag::Ne => CmpOp::Ne,
            _ => return self.fail(Kind::Syntax, ot.line, format!("expected a comparison, found '{}'", self.text(ot))),
        };
        self.pos += 1;
        let r = self.expr()?;
        Ok(Atom::Cmp { op, l, r })
    }

    fn bool_state(&self, t: Token) -> Option<u8> {
        if t.tag != Tag::Ident
            || self.find_param(self.text(t)).is_some()
            || self.find_local(self.text(t)).is_some()
            || self.find_const(self.text(t)).is_some()
        {
            return None;
        }
        let st = self.find_state(self.text(t))?;
        if self.states[st as usize].boolean { Some(st) } else { None }
    }

    fn expr(&mut self) -> R<ExprId> {
        let mut l = self.term()?;
        while matches!(self.peek().tag, Tag::Plus | Tag::Minus) {
            let add = self.peek().tag == Tag::Plus;
            self.pos += 1;
            let r = self.term()?;
            l = self.add_expr(if add { Expr::Add(l, r) } else { Expr::Sub(l, r) });
        }
        Ok(l)
    }

    fn term(&mut self) -> R<ExprId> {
        let t = self.peek();
        match t.tag {
            Tag::Number => {
                self.pos += 1;
                let Some(v) = U256::parse(self.text(t)) else {
                    return self.fail(Kind::Syntax, t.line, format!("bad u256 literal '{}'", self.text(t)));
                };
                Ok(self.add_expr(Expr::Lit(v)))
            }
            Tag::LParen => {
                self.pos += 1;
                let e = self.expr()?;
                self.expect(Tag::RParen)?;
                Ok(e)
            }
            Tag::Ident if !self.in_op && self.is_word(t, "sum") => {
                // sum(m) in a linear invariant: the sum of every entry of m.
                let m = self.sum()?;
                Ok(self.add_expr(Expr::Sum(m)))
            }
            Tag::Ident => {
                self.pos += 1;
                let name = self.text(t);
                if name == "max_u256" {
                    return Ok(self.add_expr(Expr::Lit(U256::MAX)));
                }
                if name == "max_u128" {
                    return Ok(self.add_expr(Expr::Lit(U256::MAX_U128)));
                }
                if name == "old" {
                    if !self.in_spec {
                        return self.fail(Kind::Syntax, t.line, "old(...) is allowed only in ensures clauses".into());
                    }
                    self.expect(Tag::LParen)?;
                    self.old_depth += 1;
                    let e = self.expr()?;
                    self.old_depth -= 1;
                    self.expect(Tag::RParen)?;
                    return Ok(e);
                }
                if let Some(i) = self.find_local(name) {
                    return Ok(self.add_expr(Expr::Local(i)));
                }
                if let Some(i) = self.find_param(name) {
                    let ty = self.params[i as usize].ty;
                    if ty != Ty::U256 && ty != Ty::U64 {
                        return self.fail(Kind::Type, t.line, format!("{} '{name}' used as a number", ty.name()));
                    }
                    return Ok(self.add_expr(Expr::Param(i)));
                }
                if let Some(c) = self.find_const(name) {
                    let c = &self.consts[c as usize];
                    if c.ty == Ty::Bytes32 || c.ty == Ty::Address {
                        return self.fail(Kind::Type, t.line, format!("{} '{name}' used as a number", c.ty.name()));
                    }
                    let v = c.value;
                    return Ok(self.add_expr(Expr::Lit(v)));
                }
                if let Some(st) = self.find_state(name) {
                    if self.states[st as usize].boolean {
                        return self.fail(Kind::Type, t.line, format!("bool '{name}' used as a number"));
                    }
                    if let Some(ty) = self.states[st as usize].opaque() {
                        return self.fail(Kind::Type, t.line, format!("{} '{name}' used as a number", ty.name()));
                    }
                    if self.states[st as usize].kind == StateKind::Scalar {
                        return Ok(self.add_expr(Expr::Scalar(st)));
                    }
                    if !self.in_op {
                        return self.fail(Kind::Type, t.line, format!("map '{name}' in an invariant: use sum({name})"));
                    }
                    let m = self.map_keys(st)?;
                    return Ok(self.add_expr(Expr::Map(m)));
                }
                self.fail(Kind::Name, t.line, format!("unknown name '{name}'"))
            }
            _ => self.fail(Kind::Syntax, t.line, format!("expected an expression, found '{}'", self.text(t))),
        }
    }
}

pub fn parse(src: &str) -> Result<Program, Diag> {
    let toks = lex(src)?;
    let mut p = Parser {
        src,
        toks,
        pos: 0,
        states: Vec::new(),
        consts: Vec::new(),
        invariants: Vec::new(),
        guards: Vec::new(),
        guard_at: Vec::new(),
        ops: Vec::new(),
        exprs: Vec::new(),
        params: Vec::new(),
        locals: Vec::new(),
        terms: Vec::new(),
        in_op: false,
        spec_exprs: Vec::new(),
        in_spec: false,
        old_depth: 0,
    };
    p.program()
}

/// Every state an operation's body may write, in order of first write.
fn writes(body: &[Stmt], out: &mut Vec<u8>) {
    for s in body {
        match &s.kind {
            StmtKind::Assign { target, .. } => {
                let st = match target {
                    LValue::Scalar(st) => *st,
                    LValue::Map(m) => m.state,
                };
                if !out.contains(&st) {
                    out.push(st);
                }
            }
            StmtKind::If { then, else_, .. } => {
                writes(then, out);
                writes(else_, out);
            }
            _ => {}
        }
    }
}
