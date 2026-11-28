// Test driver for src-tl/crypto/transcript.tl, linked by
// tests/crypto_transcript.tl with drivers/vec_lib.tl. Runs a script on
// stdin, one op per line on the current transcript, hex fields ("-"
// empty); '#' lines are comments:
//   N VER NS          t = Transcript::new(NS, V0 (0) / V1 (1))
//   R                 t = Transcript::resume(t.summarize(), version)
//   a DATA / c DATA   t.append / t.commit
//   f LABEL           t = t.fork(LABEL)
//   s SUM             expect t.summarize() == SUM
//   F LABEL SUM       expect t.fork(LABEL).summarize() == SUM
//   n LABEL SEEK OUT  expect t.noise(LABEL) bytes SEEK..SEEK+len(OUT) == OUT
//                     (also read as one stream from 0 and compared; SEEK
//                     at most VL_TOKCAP)
// Prints MISMATCH lines and "transcript: ok / total vectors"; exit 1 unless
// all pass.

const TD_WCAP = 131072;

var td_m_sum: [u8; 32] = "transcript: ";
var td_t: [u8; TR_BYTES];
var td_u: [u8; TR_BYTES];
var td_s: [u8; 32];
var td_o: [u8; VL_TOKCAP];
var td_w: [u8; TD_WCAP];

fn td_vec() -> u64 {
    let t = bufaddr(td_t);
    let s = bufaddr(td_s);
    let c = vl_c0();
    if c == 'N' {
        tr_new(t, vl_bytes(2), vl_blen(2), vl_num(1));
        return 0;
    }
    if c == 'R' {
        tr_summarize(t, s);
        return tr_resume(t, s, tr_version(t));
    }
    if c == 'a' {
        return tr_append(t, vl_bytes(1), vl_blen(1));
    }
    if c == 'c' {
        return tr_commit(t, vl_bytes(1), vl_blen(1));
    }
    if c == 'f' {
        return tr_fork(t, vl_bytes(1), vl_blen(1), t);
    }
    if c == 's' {
        tr_summarize(t, s);
        return vl_check(vl_eq(s, 32, 1), s, 32);
    }
    if c == 'F' {
        let u = bufaddr(td_u);
        tr_fork(t, vl_bytes(1), vl_blen(1), u);
        tr_summarize(u, s);
        return vl_check(vl_eq(s, 32, 2), s, 32);
    }
    if c == 'n' {
        let seek = vl_num(2);
        if seek > VL_TOKCAP {
            exit(5);
        }
        let outn = vl_blen(3);
        let o = bufaddr(td_o);
        let l = vl_bytes(1);
        let ln = vl_blen(1);
        tr_noise_seek(t, l, ln, seek, o, outn);
        tr_noise(t, l, ln, bufaddr(td_w), seek + outn);
        let same = 1;
        let i = 0;
        while i < outn fuel VL_TOKCAP {
            if td_w[seek + i] != td_o[i] {
                same = 0;
            }
            i = i + 1;
        }
        return vl_check(same & vl_eq(o, outn, 3), o, outn);
    }
    exit(5);
    return 0;
}

fn transcript_drv_main() -> u64 {
    read_all();
    let it = 0;
    while it < MAX_SRC && vl_next() == 1 fuel MAX_SRC {
        it = it + 1;
        td_vec();
    }
    return vl_done(bufaddr(td_m_sum), 32);
}
