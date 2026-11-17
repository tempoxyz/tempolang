// Live follower support (node lane, follow): streaming stdin for the vector
// lines of node/fetch.sh, a wall clock, and the ring of recent parents the
// follower rolls back to on a reorg. Build after node/vectors.tl and
// node/import.tl; the driver is drivers/node_follow.tl.
//
// vectors.tl's read_in() reads stdin to EOF; a follower cannot wait for EOF,
// so fol_line() reads only until the next complete line is buffered and
// compacts consumed input so a run of any length fits in inb.

var fol_eof: u64;
var fol_scan: u64;   // inb[ip..fol_scan] holds no newline
var fol_ts: u64;     // arena 16: struct timespec
var fol_skip: u64;   // dropping the rest of a line longer than IN_CAP
var fol_ncap: u64;   // lines dropped that way (cap_full CAP_INPUT)

@total fn fol_init() -> u64 {
    fol_ts = nd_alloc(16);
    fol_ring_init();
    return 0;
}

// Wall clock in microseconds (clock_gettime(CLOCK_REALTIME), syscall 228).
fn fol_now_us() -> u64 {
    syscall6(228, 0, fol_ts, 0, 0, 0, 0);
    return load64(fol_ts) * 1000000 + load64(fol_ts + 8) / 1000;
}

fn fol_compact() -> u64 {
    let n = in_len - ip;
    let i = 0;
    while i < n fuel IN_CAP {
        inb[i] = inb[ip + i];
        i = i + 1;
    }
    fol_scan = fol_scan - ip;
    in_len = n;
    ip = 0;
    return 0;
}

// Blocks until inb[ip..] starts with a complete line (leading blanks
// skipped). 1 when one is there (or an unterminated last line at EOF), 0 at
// EOF with nothing left.
fn fol_line() -> u64 {
    while 1 fuel 1000000000 {
        if fol_skip == 1 {
            // Drop input up to the end of the oversized line.
            while ip < in_len && inb[ip] != '\n' fuel IN_CAP {
                ip = ip + 1;
            }
            if ip < in_len {
                fol_skip = 0;
            } else {
                ip = 0;
                in_len = 0;
                fol_scan = 0;
            }
        }
        skip_sp();
        if fol_scan < ip {
            fol_scan = ip;
        }
        // eight bytes at a time while none is a newline (a zero byte of
        // x ^ 0x0a.. sets its top bit in (x - 0x01..) & ~x & 0x80..)
        let base = bufaddr(inb);
        while fol_scan + 8 <= in_len fuel IN_CAP {
            let x = load64(base + fol_scan) ^ 0x0a0a0a0a0a0a0a0a;
            if (wsub(x, 0x0101010101010101) & not(x) & 0x8080808080808080) != 0 {
                break;
            }
            fol_scan = fol_scan + 8;
        }
        while fol_scan < in_len fuel IN_CAP {
            if inb[fol_scan] == '\n' {
                return 1;
            }
            fol_scan = fol_scan + 1;
        }
        if fol_eof == 1 {
            if ip < in_len {
                return 1;
            }
            return 0;
        }
        if ip > 0 && (ip > IN_CAP / 4 || in_len == IN_CAP) {
            fol_compact();
        }
        if in_len == IN_CAP && fol_skip == 0 {
            // One line longer than the buffer: drop it (its block never
            // imports; the next block re-anchors) and count it.
            cap_hit(CAP_INPUT);
            fol_ncap = fol_ncap + 1;
            fol_skip = 1;
            ip = in_len;
            continue;
        }
        let r = read(0, inb, in_len, IN_CAP - in_len);
        if r == 0 || r > IN_CAP {
            fol_eof = 1;
        } else {
            in_len = in_len + r;
        }
    }
    return 0;
}

// ---- ring of accepted blocks: the parent record imp_advance leaves ----
// Slot number % FOL_RING holds block number's hash and the imp_p_* fields
// it set, so a block whose parent is a recent block other than the last
// one (a reorg, or the fetcher re-sending from a common ancestor) links to
// it instead.
const FOL_RING = 1024;
const FOL_NONE = 18446744073709551615;
var fol_r_num: [u64; FOL_RING];
var fol_r_ms: [u64; FOL_RING];
var fol_r_gl: [u64; FOL_RING];
var fol_r_gu: [u64; FOL_RING];
var fol_r_bf: [u64; FOL_RING];
var fol_r_ex: [u64; FOL_RING];
var fol_r_bu: [u64; FOL_RING];
var fol_r_hash: u64;   // 32 per slot
var fol_r_root: u64;   // 32 per slot

@total fn fol_ring_init() -> u64 {
    fol_r_hash = nd_alloc(FOL_RING * 32);
    fol_r_root = nd_alloc(FOL_RING * 32);
    let i = 0;
    while i < FOL_RING fuel FOL_RING {
        fol_r_num[i] = FOL_NONE;
        i = i + 1;
    }
    return 0;
}

// After imp_advance: remember the parent record it set.
@total fn fol_ring_save() -> u64 {
    let s = imp_p_number % FOL_RING;
    fol_r_num[s] = imp_p_number;
    fol_r_ms[s] = imp_p_ms;
    fol_r_gl[s] = imp_p_gas_limit;
    fol_r_gu[s] = imp_p_gas_used;
    fol_r_bf[s] = imp_p_base_fee;
    fol_r_ex[s] = imp_p_excess;
    fol_r_bu[s] = imp_p_blob_used;
    mem_copy(fol_r_hash + s * 32, imp_p_hash, 32);
    mem_copy(fol_r_root + s * 32, imp_p_state_root, 32);
    return 0;
}

// 1 when block num with hash h32 is in the ring.
@total fn fol_ring_has(num: u64, h32: u64) -> u64 {
    let s = num % FOL_RING;
    if fol_r_num[s] != num {
        return 0;
    }
    return mem_eq(fol_r_hash + s * 32, h32, 32);
}

// Makes ring block num the parent again (caller checked fol_ring_has).
@total fn fol_ring_restore(num: u64) -> u64 {
    let s = num % FOL_RING;
    imp_have_parent = 1;
    imp_p_number = num;
    imp_p_ms = fol_r_ms[s];
    imp_p_gas_limit = fol_r_gl[s];
    imp_p_gas_used = fol_r_gu[s];
    imp_p_base_fee = fol_r_bf[s];
    imp_p_excess = fol_r_ex[s];
    imp_p_blob_used = fol_r_bu[s];
    mem_copy(imp_p_hash, fol_r_hash + s * 32, 32);
    mem_copy(imp_p_state_root, fol_r_root + s * 32, 32);
    return 0;
}

// Forgets ring blocks above num (they are on the abandoned branch).
@total fn fol_ring_drop_above(num: u64, upto: u64) -> u64 {
    if num == 0xffffffffffffffff || upto == 0xffffffffffffffff {
        rt_fatal(97);                   // num + 1 or the walk past upto overflows: halts as the old loop trapped
        return 0;
    }
    let k = wadd(num, 1);
    let n = 0;
    while n < FOL_RING && k <= upto fuel FOL_RING {
        n = n + 1;
        let s = k % FOL_RING;
        if fol_r_num[s] == k {
            fol_r_num[s] = FOL_NONE;
        }
        k = wadd(k, 1);
    }
    if k <= upto {
        rt_fatal(97);                   // more than FOL_RING blocks: halts where the old walk ran out of fuel
    }
    return 0;
}
@legacy;
