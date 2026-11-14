// Mutant selector for scripts/mutate.sh (mutant schemata): the runner
// rewrites each sampled site of a source file into both versions, chosen at
// run time by tlmut (if tlmut == K { mutated } else { original }), appends
// this file to the build list and calls tlmut_init() first thing in main.
// One build then serves every sampled mutant: TLMUT=K in the environment
// selects mutant K; without TLMUT (or with 0) the program is the original.

var tlmut: u64;
var tlmut_path: [u8; 24] = "/proc/self/environ";
var tlmut_buf: [u8; 65536];

fn tlmut_init() -> u64 {
    tlmut = 0;
    let fd = syscall6(2, bufaddr(tlmut_path), 0, 0, 0, 0, 0);
    if fd > 1048576 {
        return 0;
    }
    let n = 0;
    while n < 65536 fuel 65536 {
        let r = syscall6(0, fd, bufaddr(tlmut_buf) + n, 65536 - n, 0, 0, 0);
        if r == 0 || r > 65536 {
            break;
        }
        n = n + r;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    // "TLMUT=" at the start of an entry (offset 0 or after a NUL).
    let i = 0;
    while i + 6 < n fuel 65536 {
        let s = 1;
        if i > 0 {
            if tlmut_buf[i - 1] != 0 {
                s = 0;
            }
        }
        if s == 1 && tlmut_buf[i] == 'T' && tlmut_buf[i + 1] == 'L' && tlmut_buf[i + 2] == 'M' && tlmut_buf[i + 3] == 'U' && tlmut_buf[i + 4] == 'T' && tlmut_buf[i + 5] == '=' {
            let j = i + 6;
            let v = 0;
            while j < n && v < 100000000 fuel 32 {
                let c = tlmut_buf[j];
                if c < '0' || c > '9' {
                    break;
                }
                v = v * 10 + c - '0';
                j = j + 1;
            }
            tlmut = v;
            return v;
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
