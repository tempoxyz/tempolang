// gen0 unit test driver (tests/gen0/run.sh): runs tests/gen0/narrow.tl's
// module (prefix tln) over the stub node: a metered read of the narrow cell
// reverts Panic(0x11) (the node's np_t20_ovf) once a byte above its 8 is
// set, and reads it otherwise.

const NP_REV = 1;
var t_ovf: u64;

// the node's Panic(0x11) revert (pc_tip20.tl)
fn np_t20_ovf() -> u64 {
    t_ovf = t_ovf + 1;
    return NP_REV;
}

// 1 when the n bytes at a are all zero (handler.tl)
fn hd_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 32 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// the stub storage word of credits[k]
fn t_word(k: u64) -> u64 {
    let a = arena_alloc(32);
    lr_set(a, k, 0, 0, 0);
    let sl = tln_slot(tln_S_credits, a, a);
    return bufaddr(t_vals) + 32 * t_ent(sl);
}

fn t_read(k: u64) -> u64 {
    let a = arena_alloc(32);
    let d = arena_alloc(32);
    lr_set(a, k, 0, 0, 0);
    tln_get(d, tln_S_credits, a, a);
    return load64(d);
}

fn main() -> u64 {
    w_init();
    tln_do_set(3, 7);
    // metered, the word fits: the value, no error
    tln_m = 1;
    tln_err = NP_OK;
    t_want(1, t_read(3), 7);
    t_want(2, tln_err, NP_OK);
    t_want(3, t_ovf, 0);
    // a byte above the field: Panic(0x11)
    store8(t_word(3) + 23, 1);
    tln_err = NP_OK;
    t_read(3);
    t_want(4, tln_err, NP_REV);
    t_want(5, t_ovf, 1);
    // the top byte too
    store8(t_word(3) + 23, 0);
    store8(t_word(3), 128);
    tln_err = NP_OK;
    t_read(3);
    t_want(6, tln_err, NP_REV);
    // unmetered (an entry's own read): the low 8 bytes
    tln_m = 0;
    tln_err = NP_OK;
    t_want(7, t_read(3), 7);
    t_want(8, tln_err, NP_OK);
    exit(t_fail);
    return t_fail;
}
