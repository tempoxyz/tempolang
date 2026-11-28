// Test driver for src-tl/crypto/transcript.tl (build: tlc build0 rt.tl
// crypto/blake3.tl crypto/transcript.tl crypto/drivers/transcript.tl -o tr).
// Runs a script on stdin, one op per line on the current transcript, hex
// fields ("-" empty); '#' lines are comments:
//   N VER NS          t = Transcript::new(NS, V0 (0) / V1 (1))
//   R                 t = Transcript::resume(t.summarize(), version)
//   a DATA / c DATA   t.append / t.commit
//   f LABEL           t = t.fork(LABEL)
//   s SUM             expect t.summarize() == SUM
//   F LABEL SUM       expect t.fork(LABEL).summarize() == SUM
//   n LABEL SEEK OUT  expect t.noise(LABEL) bytes SEEK..SEEK+len(OUT) == OUT
//                     (also read as one stream from 0 and compared)
// Prints MISMATCH lines and "transcript: ok / total vectors"; exit 1 unless
// all pass.

var td_arg: [u8; 16];
var td_ts: [u64; 8];
var td_te: [u64; 8];
var td_nt: u64;
var td_ok: u64;
var td_total: u64;
var td_line: u64;
var td_mem: u64;
var td_top: u64;

fn td_hx(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    exit(4);
    return 0;
}

fn td_nib(v: u64) -> u64 {
    if v < 10 {
        return '0' + v;
    }
    return 'a' + v - 10;
}

// Split src[s..e] on blanks into td_ts/td_te (at most 8 tokens).
fn td_split(s: u64, e: u64) -> u64 {
    td_nt = 0;
    let p = s;
    while p < e fuel MAX_SRC {
        while p < e && src[p] == ' ' fuel MAX_SRC {
            p = p + 1;
        }
        if p == e {
            break;
        }
        let q = p;
        while q < e && src[q] != ' ' fuel MAX_SRC {
            q = q + 1;
        }
        if td_nt < 8 {
            td_ts[td_nt] = p;
            td_te[td_nt] = q;
        }
        td_nt = td_nt + 1;
        p = q;
    }
    return td_nt;
}

// Byte length of token k's hex ("-" is empty).
fn td_blen(k: u64) -> u64 {
    if td_te[k] - td_ts[k] == 1 && src[td_ts[k]] == '-' {
        return 0;
    }
    return (td_te[k] - td_ts[k]) / 2;
}

// Token k's bytes into a fresh arena slice; returns its address.
fn td_bytes(k: u64) -> u64 {
    let n = td_blen(k);
    let a = td_top;
    let i = 0;
    while i < n fuel MAX_SRC {
        store8(a + i, td_hx(src[td_ts[k] + 2 * i]) * 16 + td_hx(src[td_ts[k] + 2 * i + 1]));
        i = i + 1;
    }
    td_top = td_top + n + 64;
    return a;
}

fn td_alloc(n: u64) -> u64 {
    let a = td_top;
    td_top = td_top + n + 64;
    return a;
}

fn td_num(k: u64) -> u64 {
    let v = 0;
    let p = td_ts[k];
    while p < td_te[k] fuel 20 {
        v = v * 10 + src[p] - '0';
        p = p + 1;
    }
    return v;
}

// 1 when token k is the word "fail".
fn td_isfail(k: u64) -> u64 {
    return td_te[k] - td_ts[k] == 4 && src[td_ts[k]] == 'f' && src[td_ts[k] + 1] == 'a';
}

// 1 when the n bytes at a equal token k's first n bytes of hex and token k
// holds exactly n bytes.
fn td_eq(a: u64, n: u64, k: u64) -> u64 {
    if td_blen(k) != n {
        return 0;
    }
    let i = 0;
    while i < n fuel MAX_SRC {
        let b = td_hx(src[td_ts[k] + 2 * i]) * 16 + td_hx(src[td_ts[k] + 2 * i + 1]);
        if load8(a + i) != b {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn td_puthex(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel MAX_SRC {
        put(td_nib(load8(a + i) >> 4));
        put(td_nib(load8(a + i) & 15));
        i = i + 1;
    }
    return 0;
}

var td_m_bad: [u8; 16] = "MISMATCH line ";
var td_m_got: [u8; 8] = " got ";

// Count one vector; print the line number and what we got on a mismatch.
fn td_check(good: u64, a: u64, n: u64) -> u64 {
    td_total = td_total + 1;
    if good == 1 {
        td_ok = td_ok + 1;
        return 0;
    }
    let i = 0;
    while td_m_bad[i] != 0 fuel 16 {
        put(td_m_bad[i]);
        i = i + 1;
    }
    put_num(td_line);
    i = 0;
    while td_m_got[i] != 0 fuel 8 {
        put(td_m_got[i]);
        i = i + 1;
    }
    td_puthex(a, n);
    put('\n');
    return 0;
}

fn td_argnum() -> u64 {
    argv(2, td_arg, 0, 16);
    let n = 0;
    let j = 0;
    while td_arg[j] >= '0' && td_arg[j] <= '9' fuel 16 {
        n = n * 10 + td_arg[j] - '0';
        j = j + 1;
    }
    return n;
}

var td_m_sum: [u8; 32] = "transcript: ";
var td_m_vec: [u8; 16] = " vectors";

// Runs td_vec on every non-empty line; prints "NAME: ok / total vectors".
fn td_run() -> u64 {
    read_all();
    td_mem = arena_alloc(MAX_SRC * 2 + 1048576);
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let e = pos;
        while e < len && src[e] != '\n' fuel MAX_SRC {
            e = e + 1;
        }
        td_line = td_line + 1;
        td_top = td_mem;
        if e > pos && src[pos] != '#' {
            td_split(pos, e);
            td_vec();
        }
        pos = e + 1;
    }
    let i = 0;
    while td_m_sum[i] != 0 fuel 32 {
        put(td_m_sum[i]);
        i = i + 1;
    }
    put_num(td_ok);
    put(' ');
    put('/');
    put(' ');
    put_num(td_total);
    i = 0;
    while td_m_vec[i] != 0 fuel 16 {
        put(td_m_vec[i]);
        i = i + 1;
    }
    put('\n');
    flush();
    if td_ok != td_total || td_total == 0 {
        return 1;
    }
    return 0;
}


var td_t: u64;
var td_u: u64;

fn td_vec() -> u64 {
    if td_t == 0 {
        td_t = arena_alloc(TR_BYTES);
        td_u = arena_alloc(TR_BYTES);
    }
    let c = src[td_ts[0]];
    if c == 'N' {
        tr_new(td_t, td_bytes(2), td_blen(2), src[td_ts[1]] - '0');
        return 0;
    }
    if c == 'R' {
        let s = td_alloc(32);
        tr_summarize(td_t, s);
        return tr_resume(td_t, s, tr_version(td_t));
    }
    if c == 'a' {
        return tr_append(td_t, td_bytes(1), td_blen(1));
    }
    if c == 'c' {
        return tr_commit(td_t, td_bytes(1), td_blen(1));
    }
    if c == 'f' {
        return tr_fork(td_t, td_bytes(1), td_blen(1), td_t);
    }
    if c == 's' {
        let o = td_alloc(32);
        tr_summarize(td_t, o);
        return td_check(td_eq(o, 32, 1), o, 32);
    }
    if c == 'F' {
        let o = td_alloc(32);
        tr_fork(td_t, td_bytes(1), td_blen(1), td_u);
        tr_summarize(td_u, o);
        return td_check(td_eq(o, 32, 2), o, 32);
    }
    if c == 'n' {
        let seek = td_num(2);
        let outn = td_blen(3);
        let o = td_alloc(outn);
        let w = td_alloc(seek + outn);
        let l = td_bytes(1);
        tr_noise_seek(td_t, l, td_blen(1), seek, o, outn);
        tr_noise(td_t, l, td_blen(1), w, seek + outn);
        let same = 1;
        let i = 0;
        while i < outn fuel MAX_SRC {
            if load8(w + seek + i) != load8(o + i) {
                same = 0;
            }
            i = i + 1;
        }
        return td_check(same && td_eq(o, outn, 3), o, outn);
    }
    exit(5);
    return 0;
}

fn transcript_drv_main() -> u64 {
    return td_run();
}
@legacy;
