// Each ct_ function below but ct_good and ct_id breaks a ctlint rule (named
// after it; early_return and taint_param also trip return and index);
// tests/crypto/ctlint/run.sh requires exactly bad.expected.
const N = 4;
var tab: [u64; 16];

fn ct_branch(x: u64) -> u64 {
    let r = 0;
    if x == 1 {
        r = 2;
    }
    return r;
}

fn ct_branch_andand(x: u64) -> u64 {
    return x == 1 && x == 2;
}

fn ct_early_return(x: u64) -> u64 {
    return x;
    return 0;
}

fn ct_loop_secret_bound(x: u64) -> u64 {
    let i = 0;
    while i < x fuel 64 {
        i = i + 1;
    }
    return i;
}

fn ct_index_secret(x: u64) -> u64 {
    return tab[x & 15];
}

fn ct_index_laundered(x: u64) -> u64 {
    let j = 0;
    j = tab[0];
    return tab[j];
}

fn ct_div_secret(x: u64) -> u64 {
    return x / 3;
}

fn ct_addr_secret(x: u64) -> u64 {
    return load64(x);
}

fn ct_call_nonct(x: u64) -> u64 {
    return helper(x);
}

// ct-public: d
fn ct_taint_param(d: u64) -> u64 {
    d = tab[d];
    return d;
}

fn helper(x: u64) -> u64 {
    if x == 0 {
        return 1;
    }
    return 2;
}

// ct-public: d
fn ct_good(d: u64, x: u64) -> u64 {
    let acc = 0;
    let i = 0;
    while i < N fuel 4 {
        let m = wsub(0, (x >> i) & 1);
        acc = acc ^ (tab[d * 4 + (i + 1) % N] & m);
        i = i + 1;
    }
    let k = N / 2;
    return ct_id(acc ^ load64(d + k));
}

fn ct_id(x: u64) -> u64 {
    return x;
}
