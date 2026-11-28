// A hand-patched DST main for the lang2 runtime before the parser emits
// its tables (tests/lang2/hand_*.tl): parse stdin as dst/stdin.tl does,
// rewrite marked constructs into lang2 table encodings (docs/ARCHITECTURE.md),
// then run the DST (dst_run). Markers:
//   e + L, L = 0x4D << 64 | C   ->  ek 9 Mul(e, C)
//   e + L, L = 0x44 << 64 | D   ->  ek 10 Div(e, D)
//   state NAME_u128             ->  st_u128 = 1
//   invariant read of scalar hk_M  ->  M[v] (KEY_BOUND), the invariant keyed
//   invariant read of scalar hs_M  ->  KSum sum(M[v]), the invariant keyed
// Build: tests/lang2/hand.files (rt sys u256 num lex parse interp x86 errs
// gen0 dst/{rng,store,native_g0,modes,steer2,main} dst/hand.tl).

fn hd_is_marker(id: u64, tag: u64) -> u64 {
    if ek[id] != 0 {
        return 0;
    }
    return limb[id * 4 + 1] == tag && limb[id * 4 + 2] == 0 && limb[id * 4 + 3] == 0 && limb[id * 4] != 0;
}

// The state named src[s..e], or NIL.
fn hd_state(s: u64, e: u64) -> u64 {
    let i = 0;
    while i < n_states fuel MAX_STATES {
        if st_e[i] - st_s[i] == e - s {
            let same = 1;
            let k = 0;
            while k < e - s fuel 64 {
                if src[st_s[i] + k] != src[s + k] {
                    same = 0;
                }
                k = k + 1;
            }
            if same {
                return i;
            }
        }
        i = i + 1;
    }
    return NIL;
}

// Rewrite invariant expression id (keyed reads); 1 when it reads a key.
fn hd_inv_expr(id: u64) -> u64 {
    let k = ek[id];
    if k == 3 {
        let s = st_s[e_a[id]];
        let n = st_e[e_a[id]] - s;
        if n > 3 && src[s] == 'h' && (src[s + 1] == 'k' || src[s + 1] == 's') && src[s + 2] == '_' {
            let m = hd_state(s + 3, s + n);
            if m == NIL {
                exit(90);
            }
            if src[s + 1] == 'k' {
                ek[id] = 4;
                e_a[id] = m;
                e_b[id] = KEY_BOUND;
                e_c[id] = NO_KEY;
            } else {
                ek[id] = 8;
                e_a[id] = m;
                e_b[id] = KEY_BOUND;
            }
            return 1;
        }
        return 0;
    }
    if k == 5 || k == 6 {
        let a = hd_inv_expr(e_a[id]);
        let b = hd_inv_expr(e_b[id]);
        return a | b;
    }
    return 0;
}

fn hd_patch() -> u64 {
    let id = 0;
    while id < n_exprs fuel MAX_EXPRS {
        if ek[id] == 5 && hd_is_marker(e_b[id], 0x4D) {
            ek[id] = 9;
            limb[e_b[id] * 4 + 1] = 0;
        } else if ek[id] == 5 && hd_is_marker(e_b[id], 0x44) {
            ek[id] = 10;
            limb[e_b[id] * 4 + 1] = 0;
        }
        id = id + 1;
    }
    let s = 0;
    while s < n_states fuel MAX_STATES {
        let a = st_s[s];
        let n = st_e[s] - a;
        if n > 5 && src[a + n - 5] == '_' && src[a + n - 4] == 'u' && src[a + n - 3] == '1' && src[a + n - 2] == '2' && src[a + n - 1] == '8' {
            st_u128[s] = 1;
        }
        s = s + 1;
    }
    let i = 0;
    while i < n_invs fuel MAX_INVS {
        if inv_kind[i] == 0 {
            let keyed = 0;
            let k = inv_a[i];
            while k < inv_a[i] + inv_b[i] fuel MAX_ATOMS {
                keyed = keyed | hd_inv_expr(a_y[k]) | hd_inv_expr(a_z[k]);
                k = k + 1;
            }
            if keyed {
                inv_kind[i] = 2;
                inv_vty[i] = 0;
            }
        }
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    init_words();
    read_all();
    let total = len;
    let z1 = 0;
    while z1 < total && src[z1] != 0 fuel MAX_SRC {
        z1 = z1 + 1;
    }
    if z1 > MAX_SRC {
        fail(K_LIMIT, 0);
    }
    len = z1;
    if lex() != 0 {
        fail(K_SYNTAX, lex_line);
    }
    program();
    hd_patch();
    return dst_run(0);
}
@legacy;
