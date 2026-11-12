//! tl0's lexer: tl-ledger's conventions (identifiers, decimal numbers with
//! _ separators, // comments), plus hex numbers, 'c' and "string" literals
//! and the operators of a systems language.

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum T {
    Ident(String),
    Num(u64),
    Str(Vec<u8>),
    P(&'static str),
    Eof,
}

#[derive(Clone, Debug)]
pub struct Tok {
    pub t: T,
    pub line: u32,
}

const PUNCT: &[&str] = &[
    "->", "==", "!=", "<=", ">=", "<<", ">>", "&&", "||", "(", ")", "{", "}", "[", "]", ";", ":", ",", ".", "+", "-",
    "*", "/", "%", "&", "|", "^", "!", "<", ">", "=",
];

fn escape(c: u8, line: u32) -> Result<u8, String> {
    Ok(match c {
        b'n' => b'\n',
        b't' => b'\t',
        b'r' => b'\r',
        b'0' => 0,
        b'\\' => b'\\',
        b'\'' => b'\'',
        b'"' => b'"',
        _ => return Err(format!("line {line}: unknown escape \\{}", c as char)),
    })
}

pub fn lex(src: &str) -> Result<Vec<Tok>, String> {
    let b = src.as_bytes();
    let (mut i, mut line) = (0usize, 1u32);
    let mut out = Vec::new();
    loop {
        while i < b.len() {
            match b[i] {
                b'\n' => {
                    line += 1;
                    i += 1;
                }
                b' ' | b'\t' | b'\r' => i += 1,
                b'/' if b.get(i + 1) == Some(&b'/') => {
                    while i < b.len() && b[i] != b'\n' {
                        i += 1;
                    }
                }
                _ => break,
            }
        }
        if i >= b.len() {
            out.push(Tok { t: T::Eof, line });
            return Ok(out);
        }
        let c = b[i];
        let start = i;
        let t = if c.is_ascii_alphabetic() || c == b'_' {
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            T::Ident(src[start..i].to_string())
        } else if c.is_ascii_digit() {
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            let s = src[start..i].replace('_', "");
            let v = match s.strip_prefix("0x") {
                Some(h) => u64::from_str_radix(h, 16),
                None => s.parse(),
            };
            T::Num(v.map_err(|_| format!("line {line}: bad number {}", &src[start..i]))?)
        } else if c == b'\'' {
            let (v, n) = match (b.get(i + 1), b.get(i + 2), b.get(i + 3)) {
                (Some(b'\\'), Some(e), Some(b'\'')) => (escape(*e, line)?, 4),
                (Some(v), Some(b'\''), _) => (*v, 3),
                _ => return Err(format!("line {line}: bad character literal")),
            };
            i += n;
            T::Num(v as u64)
        } else if c == b'"' {
            i += 1;
            let mut s = Vec::new();
            loop {
                match b.get(i) {
                    None | Some(b'\n') => return Err(format!("line {line}: unterminated string")),
                    Some(b'"') => break,
                    Some(b'\\') => {
                        s.push(escape(*b.get(i + 1).unwrap_or(&b' '), line)?);
                        i += 2;
                    }
                    Some(c) => {
                        s.push(*c);
                        i += 1;
                    }
                }
            }
            i += 1;
            T::Str(s)
        } else if let Some(p) = PUNCT.iter().find(|p| b[i..].starts_with(p.as_bytes())) {
            i += p.len();
            T::P(p)
        } else {
            return Err(format!("line {line}: unexpected character {:?}", src[i..].chars().next().unwrap()));
        };
        out.push(Tok { t, line });
    }
}
