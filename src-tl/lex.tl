// The tl-ledger lexer in tl0 (needs rt.tl): lex() fills the token table
// with src/parse.rs's Tag numbers (Ident 0 .. Bang 23, Eof 24), the byte span and the
// line of each token. On a byte tl-ledger does not know it returns 1 with
// the line in lex_line, as tempolang::parse::lex returns a syntax error.

const MAX_TOKS = 1048577;

const T_IDENT = 0;
const T_NUMBER = 1;
const T_LPAREN = 2;
const T_RPAREN = 3;
const T_LBRACE = 4;
const T_RBRACE = 5;
const T_LBRACKET = 6;
const T_RBRACKET = 7;
const T_COLON = 8;
const T_SEMI = 9;
const T_COMMA = 10;
const T_ASSIGN = 11;
const T_PLUS_ASSIGN = 12;
const T_MINUS_ASSIGN = 13;
const T_PLUS = 14;
const T_MINUS = 15;
const T_EQ = 16;
const T_NE = 17;
const T_LE = 18;
const T_LT = 19;
const T_GE = 20;
const T_GT = 21;
const T_ANDAND = 22;
const T_BANG = 23;
const T_EOF = 24;
const T_STAR = 25;
const T_SLASH = 26;

var tk_tag: [u64; MAX_TOKS];
var tk_s: [u64; MAX_TOKS];
var tk_e: [u64; MAX_TOKS];
var tk_line: [u64; MAX_TOKS];
@capacity(MAX_TOKS, fatal) var n_tok: u64;
var lex_line: u64;
// 1 when lex() returned 1 because the token table is full.
var lex_full: u64;
// The byte offset of that byte.
var lex_pos: u64;

@total fn is_alpha(c: u64) -> u64 {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

@total fn is_digit(c: u64) -> u64 {
    return c >= '0' && c <= '9';
}

@total fn is_word(c: u64) -> u64 {
    return is_alpha(c) || is_digit(c) || c == '_';
}

// Two-character operators: += -= == != <= >= &&, else 99.
@total fn pair(c: u64, d: u64) -> u64 {
    if d == '=' {
        if c == '+' { return T_PLUS_ASSIGN; }
        if c == '-' { return T_MINUS_ASSIGN; }
        if c == '=' { return T_EQ; }
        if c == '!' { return T_NE; }
        if c == '<' { return T_LE; }
        if c == '>' { return T_GE; }
    }
    if c == '&' && d == '&' {
        return T_ANDAND;
    }
    return 99;
}

// One-character tokens, else 99.
@total fn single(c: u64) -> u64 {
    if c == '(' { return T_LPAREN; }
    if c == ')' { return T_RPAREN; }
    if c == '{' { return T_LBRACE; }
    if c == '}' { return T_RBRACE; }
    if c == '[' { return T_LBRACKET; }
    if c == ']' { return T_RBRACKET; }
    if c == ':' { return T_COLON; }
    if c == ';' { return T_SEMI; }
    if c == ',' { return T_COMMA; }
    if c == '=' { return T_ASSIGN; }
    if c == '+' { return T_PLUS; }
    if c == '-' { return T_MINUS; }
    if c == '<' { return T_LT; }
    if c == '>' { return T_GT; }
    if c == '!' { return T_BANG; }
    if c == '*' { return T_STAR; }
    if c == '/' { return T_SLASH; }
    return 99;
}

@total fn add_tok(tag: u64, s: u64, e: u64, line: u64) -> u64 {
    if n_tok >= MAX_TOKS {
        rt_fatal(1);
    }
    tk_tag[n_tok] = tag;
    tk_s[n_tok] = s;
    tk_e[n_tok] = e;
    tk_line[n_tok] = line;
    n_tok = n_tok + 1;
    return 0;
}

@total fn lex() -> u64 {
    let i = 0;
    let line = 1;
    let n = len;
    if n > MAX_SRC {
        rt_fatal(1);
    }
    // Each pass adds a token or returns, and the table holds MAX_TOKS.
    let pass = 0;
    while pass < MAX_TOKS fuel MAX_TOKS {
        // One byte per step; a // comment runs to its newline.
        let cmt = 0;
        while i < n && i < MAX_SRC fuel MAX_SRC {
            let c = src[i];
            if c == '\n' {
                if line <= MAX_SRC {
                    line = line + 1;
                }
                cmt = 0;
            } else if cmt != 0 {
                cmt = 1;
            } else if c == ' ' || c == '\t' || c == '\r' {
                cmt = 0;
            } else if c == '/' && at(i + 1) == '/' {
                cmt = 1;
            } else {
                break;
            }
            i = i + 1;
        }
        if i >= n || i >= MAX_SRC {
            add_tok(T_EOF, i, i, line);
            return 0;
        }
        let start = i;
        let c = src[i];
        let tag = 99;
        if is_alpha(c) || c == '_' {
            while i < n && i < MAX_SRC && is_word(src[i]) fuel MAX_SRC {
                i = i + 1;
            }
            tag = T_IDENT;
        } else if is_digit(c) {
            while i < n && i < MAX_SRC && is_word(src[i]) fuel MAX_SRC {
                i = i + 1;
            }
            tag = T_NUMBER;
        } else {
            tag = pair(c, at(i + 1));
            if tag != 99 {
                i = i + 2;
            } else {
                tag = single(c);
                if tag == 99 {
                    lex_line = line;
                    lex_pos = start;
                    return 1;
                }
                i = i + 1;
            }
        }
        // The table's last slot is for Eof: past it, a limit, not a trap.
        if n_tok + 2 > MAX_TOKS {
            lex_line = line;
            lex_pos = start;
            lex_full = 1;
            return 1;
        }
        add_tok(tag, start, i, line);
        pass = pass + 1;
    }
    rt_fatal(1);
    return 0;
}
@legacy;
