// tests/jit_stores driver: crypto/bls12381_jit.tl's generated code
// (bj_init); "R LO HI fe" for the slot block fe (bls12381_fp.tl, bj_fe) the code
// addresses by its fixed address, one "E ADDR NAME" per call2 entry, then
// "W" (check.py, run.sh).

var js_nm: [u8; 256] = "mul sqr mul2 add sub addnr fp2mul fp2sqr fp6mul fp12mul fp12sqr cycsqr mulline g1add g1dbl g2add g2dbl inv sqrt pm34 x2 mldbl mladd xq hmul1 hmul2 lk1 lk2 fe \0";

fn js_word(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while n < k && i < 256 fuel 256 {
        if js_nm[i] == ' ' {
            n = n + 1;
        }
        i = i + 1;
    }
    while i < 256 && js_nm[i] != ' ' && js_nm[i] != 0 fuel 256 {
        put(js_nm[i]);
        i = i + 1;
    }
    return 0;
}

fn js_e(a: u64, k: u64) -> u64 {
    if a == 0 {
        return 0;
    }
    put('E');
    put(' ');
    put_num(a);
    put(' ');
    js_word(k);
    put(10);
    return 0;
}

fn main() -> u64 {
    bj_init();
    put('R');
    put(' ');
    put_num(bj_fe);
    put(' ');
    put_num(wadd(bj_fe, 8 * 98304));
    put(' ');
    js_word(28);
    put(10);
    js_e(bj_f_mul, 0);
    js_e(bj_f_sqr, 1);
    js_e(bj_f_mul2, 2);
    js_e(bj_f_add, 3);
    js_e(bj_f_sub, 4);
    js_e(bj_f_addnr, 5);
    js_e(bj_f_fp2mul, 6);
    js_e(bj_f_fp2sqr, 7);
    js_e(bj_f_fp6mul, 8);
    js_e(bj_f_fp12mul, 9);
    js_e(bj_f_fp12sqr, 10);
    js_e(bj_f_cycsqr, 11);
    js_e(bj_f_mulline, 12);
    js_e(bj_f_g1add, 13);
    js_e(bj_f_g1dbl, 14);
    js_e(bj_f_g2add, 15);
    js_e(bj_f_g2dbl, 16);
    js_e(bj_f_inv, 17);
    js_e(bj_f_sqrt, 18);
    js_e(bj_f_pm34, 19);
    js_e(bj_f_x2, 20);
    js_e(bj_f_mldbl, 21);
    js_e(bj_f_mladd, 22);
    js_e(bj_f_xq, 23);
    js_e(bj_f_hmul1, 24);
    js_e(bj_f_hmul2, 25);
    js_e(bj_f_lk1, 26);
    js_e(bj_f_lk2, 27);
    put('W');
    put(10);
    flush();
    read_all();
    return 0;
}
