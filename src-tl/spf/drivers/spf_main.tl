// spf drivers/spf_main.tl: the only impure file of the SPF (docs/ARCHITECTURE.md, Zone SPF).
// Owner: driver+assembly lane. Built after the core lists:
//   tlc build0 $(tests/spf/files.sh src-tl/spf/drivers/spf_main.tl) -o spf
// 1. reads the whole SPFW witness from stdin into arena memory (which also maps the
//    core's whole bump arena: arena_alloc maps it once, on first use);
// 2. enters seccomp strict mode: prctl(PR_SET_SECCOMP, SECCOMP_MODE_STRICT), after which
//    only read, write, _exit and sigreturn are allowed (any other syscall kills the process);
// 3. calls the pure spf_run(in, n, out, cap), which writes the result line;
// 4. writes that line to stdout and exits 0.
// Exit codes: 2 read error, 3 witness larger than SM_IN_CAP, 4 prctl refused.

const SM_IN_CAP = 1073741824;    // 1 GiB of witness at most (address space only until touched)
const SM_OUT_CAP = 4096;
const SM_SYS_READ = 0;
const SM_SYS_PRCTL = 157;
const SM_PR_SET_SECCOMP = 22;
const SM_SECCOMP_MODE_STRICT = 1;

var sm_out: [u8; SM_OUT_CAP];

fn main() -> u64 {
    let inb = arena_alloc(SM_IN_CAP);
    let n = 0;
    while 1 fuel 1073741825 {
        let r = syscall6(SM_SYS_READ, 0, inb + n, SM_IN_CAP - n, 0, 0, 0);
        if r == 0 {
            break;
        }
        if r > SM_IN_CAP {
            exit(2);
        }
        n = n + r;
        if n == SM_IN_CAP {
            exit(3);
        }
    }
    if syscall6(SM_SYS_PRCTL, SM_PR_SET_SECCOMP, SM_SECCOMP_MODE_STRICT, 0, 0, 0, 0) != 0 {
        exit(4);
    }
    let len = spf_run(inb, n, bufaddr(sm_out), SM_OUT_CAP);
    let off = 0;
    while off < len fuel SM_OUT_CAP {
        let w = write(1, sm_out, off, len - off);
        if w > SM_OUT_CAP {
            return 5;
        }
        off = off + w;
    }
    return 0;
}
@legacy;
