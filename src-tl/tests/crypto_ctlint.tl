// ctlint (crypto/ctlint.tl): every rule fires on tests/crypto/ctlint/bad.tl
// with exactly bad.expected's output and a nonzero exit, and the crypto
// sources src-tl/crypto/*.tl (listed with getdents64, concatenated as
// "cat crypto/*.tl" would), followed by tests/crypto/ctlint/required.tl
// (the secret entry points that must be checked), are clean. Run by
// scripts/test.sh.

var tc_bad: [u8; 64] = "tests/crypto/ctlint/bad.tl";
var tc_exp: [u8; 64] = "tests/crypto/ctlint/bad.expected";
var tc_dir: [u8; 32] = "src-tl/crypto/";
var tc_req: [u8; 64] = "tests/crypto/ctlint/required.tl";
var tc_path: [u8; 256];
var tc_dents: [u8; 32768];
var tc_l1: [u8; 32] = "ctlint bad.tl";
var tc_l2: [u8; 32] = "ctlint src-tl/crypto/*.tl";
var tc_l3: [u8; 16] = "ctlint";
var tc_n: u64;
var tc_nf: u64;

// The crypto sources concatenated in an arena buffer of tc_n bytes.
fn tc_sources() -> u64 {
    let all = arena_alloc(CI_CAP);
    tc_n = 0;
    tc_nf = 0;
    let fd = ci_open(bufaddr(tc_dir));
    while 1 fuel 1000 {
        let r = syscall6(217, fd, bufaddr(tc_dents), 32768, 0, 0, 0);
        if r == 0 || ci_neg(r) {
            break;
        }
        let p = 0;
        while p < r fuel 32768 {
            let reclen = tc_dents[p + 16] + 256 * tc_dents[p + 17];
            let typ = tc_dents[p + 18];
            let l = 0;
            while tc_dents[p + 19 + l] != 0 fuel 256 {
                l = l + 1;
            }
            let q = p + 19 + l;
            if (typ == 8 || typ == 0) && l > 3 && tc_dents[q - 3] == '.' && tc_dents[q - 2] == 't' && tc_dents[q - 1] == 'l' {
                let n = 0;
                while tc_dir[n] != 0 fuel 32 {
                    tc_path[n] = tc_dir[n];
                    n = n + 1;
                }
                let i = 0;
                while i < l && n < 255 fuel 256 {
                    tc_path[n] = tc_dents[p + 19 + i];
                    n = n + 1;
                    i = i + 1;
                }
                tc_path[n] = 0;
                ci_file(bufaddr(tc_path));
                i = 0;
                while i < ci_n fuel CI_CAP {
                    store8(all + tc_n + i, load8(ci_buf + i));
                    i = i + 1;
                }
                tc_n = tc_n + ci_n;
                tc_nf = tc_nf + 1;
            }
            p = p + reclen;
        }
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    // then the secret entry points that must stay checked
    ci_file(bufaddr(tc_req));
    let j = 0;
    while j < ci_n fuel CI_CAP {
        store8(all + tc_n + j, load8(ci_buf + j));
        j = j + 1;
    }
    tc_n = tc_n + ci_n;
    return all;
}

fn main() -> u64 {
    let pid = ci_spawn(ci_open(bufaddr(tc_bad)));
    if pid == 0 {
        exit(ctlint_drv_main());
    }
    ci_join(pid);
    // bad.tl must fail the lint: a clean exit (or a trap) is the failure.
    if ci_code != 0 && ci_code < 128 {
        ci_code = 0;
    } else {
        ci_code = 1;
    }
    ci_expect(bufaddr(tc_l1), bufaddr(tc_exp), 0, 0);
    let all = tc_sources();
    pid = ci_spawn(ci_memin(all, tc_n));
    if pid == 0 {
        exit(ctlint_drv_main());
    }
    ci_join(pid);
    let ok = 0;
    if ci_code == 0 {
        ok = tc_nf;
    }
    ci_self(bufaddr(tc_l2), ok, tc_nf);
    return ci_done(bufaddr(tc_l3));
}
@legacy;
