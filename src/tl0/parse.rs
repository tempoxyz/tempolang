//! tl0's parser.
//!
//! program := item*
//! item    := "const" ident "=" cexpr ";"
//!          | "struct" ident "{" (ident ":" type ",")* "}"
//!          | "var" ident ":" type ["=" string] ";"
//!          | "fn" ident "(" [ident ":" type ("," ident ":" type)*] ")" ["->" type] block
//! type    := "u64" | "u8" | "[" type ";" cexpr "]" | ident
//! cexpr   := an expr of numbers, earlier consts, + - * / % << >> & | ^ and
//!            ( ), folded at compile time (u64 overflow, / or % by zero and
//!            shifts above 63 are errors); a lone ident may name a later const
//! block   := "{" stmt* "}"
//! stmt    := "let" ident [":" type] "=" expr ";"
//!          | "if" expr block ["else" (block | if-stmt)]
//!          | "while" expr "fuel" (number | ident) block
//!          | "return" [expr] ";" | "break" ";" | "continue" ";"
//!          | expr ["=" expr] ";"
//! expr    := precedence climbing over || && (== != < <= > >=) | ^ & (<< >>) (+ -) (* / %),
//!            then "!" unary, then postfix: name, call, a[i], s.f, ( expr )

use std::collections::HashMap;

use super::lex::{T, Tok, lex};

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Ty {
    U8,
    U64,
    Arr(Box<Ty>, u64),
    ArrNamed(Box<Ty>, String),
    Struct(String),
}

#[derive(Clone, Debug)]
pub enum Ex {
    Num(u64),
    Name(String),
    Call(String, Vec<Ex>),
    Index(Box<Ex>, Box<Ex>),
    Field(Box<Ex>, String),
    Bin(&'static str, Box<Ex>, Box<Ex>),
    Not(Box<Ex>),
}

#[derive(Clone, Debug)]
pub enum St {
    Let(String, Ex),
    Assign(Ex, Ex),
    Expr(Ex),
    If(Ex, Vec<St>, Vec<St>),
    /// while cond fuel N body: N a number or a const's name.
    While(Ex, Ex, Vec<St>),
    Return(Option<Ex>),
    Break,
    Continue,
}

#[derive(Clone, Debug)]
pub struct Func {
    pub name: String,
    pub line: u32,
    pub params: Vec<String>,
    pub body: Vec<St>,
}

#[derive(Clone, Debug)]
pub enum Item {
    Const(String, u64),
    Struct(String, Vec<(String, Ty)>),
    Var(String, Ty, Option<Vec<u8>>),
    Func(Func),
}

const KEYWORDS: &[&str] =
    &["const", "struct", "var", "fn", "let", "if", "else", "while", "fuel", "return", "break", "continue"];

struct P {
    toks: Vec<Tok>,
    pos: usize,
    /// Consts declared so far, for constant expressions.
    consts: HashMap<String, u64>,
}

type R<T> = Result<T, String>;

impl P {
    fn peek(&self) -> &T {
        &self.toks[self.pos].t
    }

    fn line(&self) -> u32 {
        self.toks[self.pos].line
    }

    fn err<X>(&self, what: &str) -> R<X> {
        Err(format!("line {}: expected {what}, found {:?}", self.line(), self.peek()))
    }

    fn is(&self, p: &str) -> bool {
        matches!(self.peek(), T::P(q) if *q == p) || matches!(self.peek(), T::Ident(s) if s == p)
    }

    fn eat(&mut self, p: &str) -> bool {
        if self.is(p) {
            self.pos += 1;
            true
        } else {
            false
        }
    }

    fn want(&mut self, p: &str) -> R<()> {
        if self.eat(p) { Ok(()) } else { self.err(&format!("'{p}'")) }
    }

    fn ident(&mut self) -> R<String> {
        match self.peek().clone() {
            T::Ident(s) if !KEYWORDS.contains(&s.as_str()) => {
                self.pos += 1;
                Ok(s)
            }
            _ => self.err("an identifier"),
        }
    }

    fn num(&mut self) -> R<u64> {
        match *self.peek() {
            T::Num(v) => {
                self.pos += 1;
                Ok(v)
            }
            _ => self.err("a number"),
        }
    }

    /// Fold a constant expression over numbers and earlier consts.
    fn eval(&self, e: &Ex, line: u32) -> R<u64> {
        let err = |m: String| Err(format!("line {line}: {m}"));
        match e {
            Ex::Num(v) => Ok(*v),
            Ex::Name(n) => match self.consts.get(n) {
                Some(v) => Ok(*v),
                None => err(format!("{n} is not an earlier const")),
            },
            Ex::Bin(op, a, b) => {
                let (a, b) = (self.eval(a, line)?, self.eval(b, line)?);
                let v = match *op {
                    "+" => a.checked_add(b),
                    "-" => a.checked_sub(b),
                    "*" => a.checked_mul(b),
                    "/" => a.checked_div(b),
                    "%" => a.checked_rem(b),
                    "<<" if b <= 63 => Some(a << b),
                    ">>" if b <= 63 => Some(a >> b),
                    "<<" | ">>" => None,
                    "&" => Some(a & b),
                    "|" => Some(a | b),
                    "^" => Some(a ^ b),
                    _ => return err(format!("operator {op} in a constant expression")),
                };
                match v {
                    Some(v) => Ok(v),
                    None => err(format!("constant {a} {op} {b} overflows, divides by zero or shifts past 63")),
                }
            }
            _ => err("a constant expression may only use numbers, consts and arithmetic".into()),
        }
    }

    fn ty(&mut self) -> R<Ty> {
        if self.eat("[") {
            let e = self.ty()?;
            self.want(";")?;
            let line = self.line();
            let t = match self.expr(0)? {
                // A const not declared yet: resolved after parsing.
                Ex::Name(n) if !self.consts.contains_key(&n) => Ty::ArrNamed(Box::new(e), n),
                x => Ty::Arr(Box::new(e), self.eval(&x, line)?),
            };
            self.want("]")?;
            return Ok(t);
        }
        let n = self.ident()?;
        Ok(match n.as_str() {
            "u64" => Ty::U64,
            "u8" => Ty::U8,
            _ => Ty::Struct(n),
        })
    }

    fn item(&mut self) -> R<Item> {
        if self.eat("const") {
            let n = self.ident()?;
            self.want("=")?;
            let line = self.line();
            let e = self.expr(0)?;
            let v = self.eval(&e, line)?;
            self.want(";")?;
            self.consts.entry(n.clone()).or_insert(v);
            Ok(Item::Const(n, v))
        } else if self.eat("struct") {
            let n = self.ident()?;
            self.want("{")?;
            let mut fs = Vec::new();
            while !self.eat("}") {
                let f = self.ident()?;
                self.want(":")?;
                fs.push((f, self.ty()?));
                if !self.eat(",") {
                    self.want("}")?;
                    break;
                }
            }
            Ok(Item::Struct(n, fs))
        } else if self.eat("var") {
            let n = self.ident()?;
            self.want(":")?;
            let t = self.ty()?;
            let init = if self.eat("=") {
                match self.peek().clone() {
                    T::Str(s) => {
                        self.pos += 1;
                        Some(s)
                    }
                    _ => return self.err("a string"),
                }
            } else {
                None
            };
            self.want(";")?;
            Ok(Item::Var(n, t, init))
        } else if self.is("fn") {
            let line = self.line();
            self.pos += 1;
            let name = self.ident()?;
            self.want("(")?;
            let mut params = Vec::new();
            while !self.eat(")") {
                params.push(self.ident()?);
                self.want(":")?;
                self.ty()?;
                if !self.eat(",") {
                    self.want(")")?;
                    break;
                }
            }
            if self.eat("->") {
                self.ty()?;
            }
            let body = self.block()?;
            Ok(Item::Func(Func { name, line, params, body }))
        } else {
            self.err("const, struct, var or fn")
        }
    }

    fn block(&mut self) -> R<Vec<St>> {
        self.want("{")?;
        let mut out = Vec::new();
        while !self.eat("}") {
            if *self.peek() == T::Eof {
                return self.err("'}'");
            }
            out.push(self.stmt()?);
        }
        Ok(out)
    }

    fn stmt(&mut self) -> R<St> {
        if self.eat("let") {
            let n = self.ident()?;
            if self.eat(":") {
                self.ty()?;
            }
            self.want("=")?;
            let e = self.expr(0)?;
            self.want(";")?;
            Ok(St::Let(n, e))
        } else if self.eat("if") {
            let c = self.expr(0)?;
            let t = self.block()?;
            let e = if self.eat("else") {
                if self.is("if") { vec![self.stmt()?] } else { self.block()? }
            } else {
                Vec::new()
            };
            Ok(St::If(c, t, e))
        } else if self.eat("while") {
            let c = self.expr(0)?;
            self.want("fuel")?;
            let f = match self.peek() {
                T::Num(_) => Ex::Num(self.num()?),
                _ => Ex::Name(self.ident()?),
            };
            Ok(St::While(c, f, self.block()?))
        } else if self.eat("return") {
            let e = if self.eat(";") {
                return Ok(St::Return(None));
            } else {
                self.expr(0)?
            };
            self.want(";")?;
            Ok(St::Return(Some(e)))
        } else if self.eat("break") {
            self.want(";")?;
            Ok(St::Break)
        } else if self.eat("continue") {
            self.want(";")?;
            Ok(St::Continue)
        } else {
            let e = self.expr(0)?;
            if self.eat("=") {
                let v = self.expr(0)?;
                self.want(";")?;
                return Ok(St::Assign(e, v));
            }
            self.want(";")?;
            Ok(St::Expr(e))
        }
    }

    fn binop(&self) -> Option<(&'static str, u8)> {
        const LEVELS: &[&[&str]] = &[
            &["||"],
            &["&&"],
            &["==", "!=", "<", "<=", ">", ">="],
            &["|"],
            &["^"],
            &["&"],
            &["<<", ">>"],
            &["+", "-"],
            &["*", "/", "%"],
        ];
        let T::P(p) = self.peek() else { return None };
        LEVELS.iter().enumerate().find(|(_, ops)| ops.contains(p)).map(|(l, _)| (*p, l as u8))
    }

    /// Precedence climbing: operators bind left to right within a level.
    fn expr(&mut self, min: u8) -> R<Ex> {
        let mut l = self.unary()?;
        while let Some((op, lvl)) = self.binop() {
            if lvl < min {
                break;
            }
            self.pos += 1;
            let r = self.expr(lvl + 1)?;
            l = Ex::Bin(op, Box::new(l), Box::new(r));
        }
        Ok(l)
    }

    fn unary(&mut self) -> R<Ex> {
        if self.eat("!") {
            return Ok(Ex::Not(Box::new(self.unary()?)));
        }
        let mut e = match self.peek().clone() {
            T::Num(v) => {
                self.pos += 1;
                Ex::Num(v)
            }
            T::P("(") => {
                self.pos += 1;
                let e = self.expr(0)?;
                self.want(")")?;
                e
            }
            _ => {
                let n = self.ident()?;
                if self.eat("(") {
                    let mut args = Vec::new();
                    while !self.eat(")") {
                        args.push(self.expr(0)?);
                        if !self.eat(",") {
                            self.want(")")?;
                            break;
                        }
                    }
                    Ex::Call(n, args)
                } else {
                    Ex::Name(n)
                }
            }
        };
        loop {
            if self.eat("[") {
                let i = self.expr(0)?;
                self.want("]")?;
                e = Ex::Index(Box::new(e), Box::new(i));
            } else if self.eat(".") {
                e = Ex::Field(Box::new(e), self.ident()?);
            } else {
                return Ok(e);
            }
        }
    }
}

pub fn parse(src: &str) -> R<Vec<Item>> {
    let mut p = P { toks: lex(src)?, pos: 0, consts: HashMap::new() };
    let mut out = Vec::new();
    // One program from several files shares one namespace per kind: values
    // (const and var), structs and fns. A second definition is an error
    // naming both lines (build0 maps them to file:line).
    let mut seen: HashMap<(u8, String), (&'static str, u32)> = HashMap::new();
    while *p.peek() != T::Eof {
        let line = p.line();
        let it = p.item()?;
        let (ns, kind, name) = match &it {
            Item::Const(n, _) => (0, "const", n),
            Item::Var(n, ..) => (0, "var", n),
            Item::Struct(n, _) => (1, "struct", n),
            Item::Func(f) => (2, "fn", &f.name),
        };
        if let Some(&(k0, l0)) = seen.get(&(ns, name.clone())) {
            return Err(format!(
                "line {line}: duplicate global {kind} {name}, first defined as {k0} {name} at line {l0}"
            ));
        }
        seen.insert((ns, name.clone()), (kind, line));
        out.push(it);
    }
    Ok(out)
}
