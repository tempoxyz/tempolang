//! Lexer and parser for .tl files.
//!
//! program  := "ledger" ident ";" item*
//! item     := "state" ident ":" type ";"
//!           | "invariant" ident ":" (sum "==" ident | ident "==" sum | cond) ";"
//!           | "op" ident "(" [param ("," param)*] ")" clause* block
//! clause   := "modifies" loc ("," loc)* ";"
//!           | "ensures" cond ["when" cond] ";"   (spec terms may use old(expr))
//! loc      := ident ["[" ident "]" ["[" ident "]"]]   (a bare map: any entry)
//! type     := "u256" | "map" "[" "address" "]" ["[" "address" "]"] "u256"
//! param    := ident ":" ("address" | "u256")
//! block    := "{" stmt* "}"
//! stmt     := "require" cond "else" ident ";"
//!           | "let" ident "=" expr ";"
//!           | lvalue ("=" | "+=" | "-=") expr ";"
//!           | "if" cond block ["else" (block | if-stmt)]
//! cond     := atom ("&&" atom)*
//! atom     := expr cmp expr          (or two address parameters with == / !=)
//! expr     := term (("+" | "-") term)*
//! term     := number | "max_u256" | "max_u128" | "(" expr ")" | ident ["[" ident "]" ["[" ident "]"]]
//!           | "old" "(" expr ")"                  (ensures clauses only)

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

/// Bounds of v0: they keep the checker's work small and bounded.
pub const MAX_STATES: usize = 16;
pub const MAX_PARAMS: usize = 6;
pub const MAX_LOCALS: usize = 8;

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
    invariants: Vec<Invariant>,
    ops: Vec<Op>,
    exprs: Vec<Expr>,
    params: Vec<Param>,
    locals: Vec<String>,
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
            || self.find_param(name).is_some()
            || self.find_local(name).is_some()
            || self.ops.iter().any(|o| o.name == name)
            || self.invariants.iter().any(|i| i.name == name)
        {
            return self.fail(Kind::Name, t.line, format!("'{name}' is already declared"));
        }
        Ok(name.to_string())
    }

    fn find_state(&self, name: &str) -> Option<u8> {
        self.states.iter().position(|s| s.name == name).map(|i| i as u8)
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
            if self.is_word(t, "state") {
                self.state()?;
            } else if self.is_word(t, "invariant") {
                self.invariant()?;
            } else if self.is_word(t, "op") {
                self.op()?;
            } else {
                return self.fail(
                    Kind::Syntax,
                    t.line,
                    format!("expected 'state', 'invariant' or 'op', found '{}'", self.text(t)),
                );
            }
        }
        Ok(Program {
            name,
            states: std::mem::take(&mut self.states),
            invariants: std::mem::take(&mut self.invariants),
            ops: std::mem::take(&mut self.ops),
            exprs: std::mem::take(&mut self.exprs),
            spec_exprs: std::mem::take(&mut self.spec_exprs),
        })
    }

    fn state(&mut self) -> R<()> {
        let kw = self.expect_word("state")?;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let mut kind = StateKind::Scalar;
        if self.is_word(self.peek(), "map") {
            self.pos += 1;
            self.expect(Tag::LBracket)?;
            self.expect_word("address")?;
            self.expect(Tag::RBracket)?;
            kind = StateKind::Map1;
            if self.peek().tag == Tag::LBracket {
                self.pos += 1;
                self.expect_word("address")?;
                self.expect(Tag::RBracket)?;
                kind = StateKind::Map2;
            }
        }
        self.expect_word("u256")?;
        self.expect(Tag::Semicolon)?;
        if self.states.len() >= MAX_STATES {
            return self.fail(Kind::Limit, kw.line, format!("more than {MAX_STATES} state variables"));
        }
        self.states.push(State { name, kind, line: kw.line });
        Ok(())
    }

    fn invariant(&mut self) -> R<()> {
        let kw = self.expect_word("invariant")?;
        let name = self.new_name()?;
        self.expect(Tag::Colon)?;
        let start = self.peek().start;
        let kind = if self.is_word(self.peek(), "sum") {
            let m = self.sum()?;
            self.expect(Tag::Eq)?;
            InvKind::Conserve { map: m, scalar: self.scalar_name()? }
        } else if self.peek().tag == Tag::Ident
            && self.peek_at(1).tag == Tag::Eq
            && self.is_word(self.peek_at(2), "sum")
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
        Ok(idx)
    }

    fn scalar_name(&mut self) -> R<u8> {
        let t = self.expect(Tag::Ident)?;
        let n = self.text(t);
        let Some(idx) = self.find_state(n) else {
            return self.fail(Kind::Name, t.line, format!("unknown state '{n}'"));
        };
        if self.states[idx as usize].kind != StateKind::Scalar {
            return self.fail(Kind::Type, t.line, format!("'{n}' is not a scalar"));
        }
        Ok(idx)
    }

    fn op(&mut self) -> R<()> {
        let kw = self.expect_word("op")?;
        let name = self.new_name()?;
        self.params = Vec::new();
        self.locals = Vec::new();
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
            let ty = if self.is_word(tt, "address") {
                Ty::Address
            } else if self.is_word(tt, "u256") {
                Ty::U256
            } else {
                return self.fail(
                    Kind::Syntax,
                    tt.line,
                    format!("expected 'address' or 'u256', found '{}'", self.text(tt)),
                );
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
                        Loc { state: st, k0: NO_KEY, k1: NO_KEY }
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
        let e = self.expr()?;
        let semi = self.expect(Tag::Semicolon)?;
        Ok(Stmt {
            line: first.line,
            text: self.src[first.start..semi.end].to_string(),
            kind: StmtKind::Assign { target, op, expr: e },
        })
    }

    fn map_keys(&mut self, st: u8) -> R<MapRef> {
        let kind = self.states[st as usize].kind;
        let k0 = self.key()?;
        let k1 = if kind == StateKind::Map2 { self.key()? } else { NO_KEY };
        Ok(MapRef { state: st, k0, k1 })
    }

    fn key(&mut self) -> R<u8> {
        self.expect(Tag::LBracket)?;
        let t = self.expect(Tag::Ident)?;
        self.expect(Tag::RBracket)?;
        let n = self.text(t);
        let Some(idx) = self.find_param(n) else {
            return self.fail(Kind::Name, t.line, format!("map key '{n}' must be an address parameter"));
        };
        if self.params[idx as usize].ty != Ty::Address {
            return self.fail(Kind::Type, t.line, format!("map key '{n}' must be an address"));
        }
        Ok(idx)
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
                    if self.params[i as usize].ty != Ty::U256 {
                        return self.fail(Kind::Type, t.line, format!("address '{name}' used as a number"));
                    }
                    return Ok(self.add_expr(Expr::Param(i)));
                }
                if let Some(st) = self.find_state(name) {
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
        invariants: Vec::new(),
        ops: Vec::new(),
        exprs: Vec::new(),
        params: Vec::new(),
        locals: Vec::new(),
        in_op: false,
        spec_exprs: Vec::new(),
        in_spec: false,
        old_depth: 0,
    };
    p.program()
}
