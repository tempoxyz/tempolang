// tvshare.tl (prefix tvh_): what the two translation validators share,
// tl0tv (src-tl/tl0tv/, docs/CERTIFIED.md) and tvx (src-tl/tvx/,
// drivers/tvx.tl): the source side's cursor in tl0c's token table and its
// reading of the tokens, the binary operators' precedence levels, the
// symbol -> function index map, and the printing of hex words and of
// '|'-separated message lists. Both build it (scripts/tl0tv.sh,
// tvx/tvx.files), so both claims rows that rest on them (docs/claims.list
// tl0tv_word, tvx_disk3) trust it.

// fn index + 1 of each function symbol (tvh_index_fns)
var tvh_fidx: [u64; SYM_CAP];

// Build the symbol -> fn index map.
@total fn tvh_index_fns() -> u64 {
    let i = 0;
    while i < n_fl && i < MAX_FN fuel MAX_FN {
        let s = fl_sym[i];
        if s < SYM_CAP {
            tvh_fidx[s] = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- tokens ----

// The current token: the source side's cursor in tl0c's token table.
var tvh_tp: u64;

// Step to the next token (not past the table).
@total fn tvh_adv() -> u64 {
    let t = tvh_tp;
    if t < MAX_TOK {
        tvh_tp = t + 1;
    }
    return 0;
}

// Token t's kind (TK_EOF past the table) and value.
@total fn tvh_kind(t: u64) -> u64 {
    if t >= MAX_TOK {
        return TK_EOF;
    }
    return tok_kind[t];
}
@total fn tvh_val(t: u64) -> u64 {
    if t >= MAX_TOK {
        return 0;
    }
    return tok_val[t];
}
// Token t is punctuation p; the identifier or keyword s.
@total fn tvh_isp(t: u64, p: u64) -> u64 {
    return tvh_kind(t) == TK_P && tvh_val(t) == p;
}
@total fn tvh_iskw(t: u64, s: u64) -> u64 {
    return tvh_kind(t) == TK_IDENT && tvh_val(t) == s;
}
// Consume punctuation p at the current token: 1 when it was there.
@total fn tvh_eatp(p: u64) -> u64 {
    if tvh_isp(tvh_tp, p) {
        tvh_adv();
        return 1;
    }
    return 0;
}

// The precedence level of the binary operator at token t (1 || .. 9 * / %;
// 0 when it is not one).
@total fn tvh_level(t: u64) -> u64 {
    if tvh_kind(t) != TK_P {
        return 0;
    }
    let p = tvh_val(t);
    if p == P_OROR {
        return 1;
    }
    if p == P_ANDAND {
        return 2;
    }
    if p == P_EQEQ || p == P_NE || p == P_LT || p == P_LE || p == P_GT || p == P_GE {
        return 3;
    }
    if p == P_PIPE {
        return 4;
    }
    if p == P_CARET {
        return 5;
    }
    if p == P_AMP {
        return 6;
    }
    if p == P_SHL || p == P_SHR {
        return 7;
    }
    if p == P_PLUS || p == P_MINUS {
        return 8;
    }
    if p == P_STAR || p == P_SLASH || p == P_PCT {
        return 9;
    }
    return 0;
}

// ---- printing ----

// v in hex, at least d digits (d <= 16), no leading zeros past them.
@total fn tvh_hex(v: u64, d: u64) -> u64 {
    let n = 16;
    while n > 1 && n > d && ((v >> ((n - 1) * 4)) & 15) == 0 fuel 16 {
        n = n - 1;
    }
    while n > 0 fuel 16 {
        n = n - 1;
        let x = (v >> ((n * 4) & 63)) & 15;
        if x < 10 {
            put('0' + x);
        } else {
            put('a' + x - 10);
        }
    }
    return 0;
}

// v as 0x and its hex digits.
@total fn tvh_put_hex(v: u64) -> u64 {
    put('0');
    put('x');
    return tvh_hex(v, 1);
}

// Message r of the list at a (n bytes): the text between its r-th and
// (r + 1)-th '|', the list ending at its first 0 byte.
@total @span(a, n) fn tvh_putsel(a: u64, n: u64, r: u64) -> u64 {
    let k = 0;
    let i = 0;
    while i < n && i < 4096 fuel 4096 {
        let c = load8(a + i);
        if c == 0 {
            return 0;
        }
        if c == '|' {
            k = wadd(k, 1);
            if k > r {
                return 0;
            }
        } else if k == r {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}
