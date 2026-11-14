// A perf map of generated code: /tmp/perf-<pid>.map, one "START SIZE name"
// line per generated function (hex, as perf reads the map of a JIT), so
// perf report and scripts/prof.sh name samples in the mmap'd pages the
// builders write (x86_jit.tl's keccak, sha256 and blake2b, secp256k1_jit.tl,
// bls12381_jit.tl, bn254_jit.tl). Off unless the environment has
// TL_PERFMAP set to something other than empty or 0, read once from
// /proc/self/environ at the first jm_on (the builders run once a process,
// so off costs that one read). A builder names a whole function with
// jm_fn, or the routines of a page with jm_mark (each start offset, in the
// order of its names) and jm_page, which sorts them and sizes each to the
// next start. Names are words of a space-separated list (a global byte
// string); a missing word reads jit<k>. Needs only rt.tl's builtins.

// 0 not read yet, 1 off, 2 on
var jm_state: u64;
var jm_fd: u64;
var jm_env_path: [u8; 24] = "/proc/self/environ";
var jm_key: [u8; 16] = "TL_PERFMAP=";
var jm_tmp: [u8; 16] = "/tmp/perf-";
var jm_ext: [u8; 8] = ".map";
var jm_line: [u8; 256];
var jm_len: u64;
var jm_at: [u64; 128];
var jm_ix: [u64; 128];
var jm_n: u64;

fn jm_env_on(e: u64, n: u64) -> u64 {
    if n < 12 {
        return 0;
    }
    let i = 0;
    while i < 11 fuel 11 {
        if load8(e + i) != jm_key[i] {
            return 0;
        }
        i = i + 1;
    }
    if n == 12 && load8(e + 11) == '0' {
        return 0;
    }
    return 1;
}

fn jm_on() -> u64 {
    if jm_state != 0 {
        return jm_state == 2;
    }
    jm_state = 1;
    let cap = 1048576;
    let b = mmap(cap);
    let n = 0;
    let fd = syscall6(2, bufaddr(jm_env_path), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 0 {
        let more = 1;
        while more == 1 && n < cap - 1 fuel 1048576 {
            let r = syscall6(0, fd, b + n, cap - 1 - n, 0, 0, 0);
            if r == 0 || slt(r, 0) == 1 {
                more = 0;
            } else {
                n = n + r;
            }
        }
        syscall6(3, fd, 0, 0, 0, 0, 0);
    }
    let i = 0;
    while i < n fuel 1048576 {
        let e = i;
        while e < n && load8(b + e) != 0 fuel 1048576 {
            e = e + 1;
        }
        if jm_env_on(b + i, e - i) == 1 {
            jm_state = 2;
        }
        i = e + 1;
    }
    syscall6(11, b, cap, 0, 0, 0, 0);
    return jm_state == 2;
}

fn jm_putc(c: u64) -> u64 {
    if jm_len < 255 {
        jm_line[jm_len] = c;
        jm_len = jm_len + 1;
    }
    return 0;
}

fn jm_puthex(v: u64) -> u64 {
    let k = 0;
    let started = 0;
    while k < 16 fuel 16 {
        let d = (v >> (60 - 4 * k)) & 15;
        if d != 0 || started == 1 || k == 15 {
            started = 1;
            if d < 10 {
                jm_putc('0' + d);
            } else {
                jm_putc('a' + d - 10);
            }
        }
        k = k + 1;
    }
    return 0;
}

fn jm_putdec(v: u64) -> u64 {
    let p = 1;
    while p <= v / 10 fuel 20 {
        p = p * 10;
    }
    while p > 0 fuel 20 {
        jm_putc('0' + (v / p) % 10);
        p = p / 10;
    }
    return 0;
}

// Opens the map for appending once; 0 when it can't be opened (then off).
fn jm_open() -> u64 {
    if jm_fd != 0 {
        return 1;
    }
    jm_len = 0;
    let i = 0;
    while jm_tmp[i] != 0 fuel 15 {
        jm_putc(jm_tmp[i]);
        i = i + 1;
    }
    jm_putdec(syscall6(39, 0, 0, 0, 0, 0, 0));
    i = 0;
    while jm_ext[i] != 0 fuel 7 {
        jm_putc(jm_ext[i]);
        i = i + 1;
    }
    jm_putc(0);
    // O_WRONLY | O_CREAT | O_APPEND, mode 0644
    let fd = syscall6(2, bufaddr(jm_line), 1089, 420, 0, 0, 0);
    if slt(fd, 0) == 1 {
        jm_state = 1;
        return 0;
    }
    jm_fd = fd;
    return 1;
}

// One line for the function at addr, size bytes, named by word k of the
// space-separated names at address names.
fn jm_fn(addr: u64, size: u64, names: u64, k: u64) -> u64 {
    if jm_on() == 0 {
        return 0;
    }
    if jm_open() == 0 {
        return 0;
    }
    jm_len = 0;
    jm_puthex(addr);
    jm_putc(' ');
    jm_puthex(size);
    jm_putc(' ');
    let p = names;
    let w = 0;
    while w < k && load8(p) != 0 fuel 4096 {
        if load8(p) == ' ' {
            w = w + 1;
        }
        p = p + 1;
    }
    if load8(p) == 0 || load8(p) == ' ' {
        jm_putc('j');
        jm_putc('i');
        jm_putc('t');
        jm_putdec(k);
    } else {
        while load8(p) != 0 && load8(p) != ' ' fuel 200 {
            jm_putc(load8(p));
            p = p + 1;
        }
    }
    jm_putc(10);
    syscall6(1, jm_fd, bufaddr(jm_line), jm_len, 0, 0, 0);
    return 0;
}

// The next routine of a page starts at offset off (names' next word).
fn jm_mark(off: u64) -> u64 {
    if jm_n < 128 {
        jm_at[jm_n] = off;
        jm_n = jm_n + 1;
    }
    return 0;
}

// The marked routines of the page at base whose code ends at offset end:
// each runs to the next mark above it (or end). Clears the marks.
fn jm_page(base: u64, end: u64, names: u64) -> u64 {
    let n = jm_n;
    jm_n = 0;
    let i = 0;
    while i < n fuel 128 {
        let j = i;
        let go = 1;
        while go == 1 fuel 128 {
            go = 0;
            if j > 0 {
                if jm_at[jm_ix[j - 1]] > jm_at[i] {
                    jm_ix[j] = jm_ix[j - 1];
                    j = j - 1;
                    go = 1;
                }
            }
        }
        jm_ix[j] = i;
        i = i + 1;
    }
    i = 0;
    while i < n fuel 128 {
        let k = jm_ix[i];
        let next = end;
        let j = i + 1;
        while j < n && next == end fuel 128 {
            if jm_at[jm_ix[j]] > jm_at[k] {
                next = jm_at[jm_ix[j]];
            }
            j = j + 1;
        }
        if next > jm_at[k] {
            jm_fn(base + jm_at[k], next - jm_at[k], names, k);
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
