// std::bytes: fixed-width byte operations on mapped memory (32-byte words,
// 20-byte addresses, big-endian u64 fields), the one copy of the helpers
// every engine file used to carry under its own prefix (st_cp32, xs_cp32,
// prl_cp32, ...).
//
// Contract (what an auditor checks instead of the bodies):
//   - std_bytes_zero32(p)        p[0..32) = 0
//   - std_bytes_cp32(d, s)       d[0..32) = s[0..32) (d == s, or no overlap)
//   - std_bytes_cp20(d, s)       d[0..20) = s[0..20) (d == s, or no overlap)
//   - std_bytes_is_zero32(p)     1 when p[0..32) are all 0, else 0
//   - std_bytes_eq32(a, b)       1 when a[0..32) == b[0..32), else 0
//   - std_bytes_be64(p)          the 8 bytes at p as a big-endian u64
//   - std_bytes_put_be64(p, v)   v big-endian at p[0..8); returns 8
// Proven by tlc check0 (tests/std/run.sh): every function is @total (no
// reachable trap) with @span on each address, so a checked caller must
// prove the 32 (20, 8) bytes are mapped (error 65 otherwise) and no access
// leaves them. No @trusted, no loops.

@total @span(p, 32) fn std_bytes_zero32(p: u64) -> u64 {
    store64(p, 0);
    store64(p + 8, 0);
    store64(p + 16, 0);
    store64(p + 24, 0);
    return 0;
}

@total @span(d, 32, s, 32) fn std_bytes_cp32(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 16, load64(s + 16));
    store64(d + 24, load64(s + 24));
    return 0;
}

@total @span(d, 20, s, 20) fn std_bytes_cp20(d: u64, s: u64) -> u64 {
    store64(d, load64(s));
    store64(d + 8, load64(s + 8));
    store64(d + 12, load64(s + 12));
    return 0;
}

@total @span(p, 32) fn std_bytes_is_zero32(p: u64) -> u64 {
    if (load64(p) | load64(p + 8) | load64(p + 16) | load64(p + 24)) == 0 {
        return 1;
    }
    return 0;
}

@total @span(a, 32, b, 32) fn std_bytes_eq32(a: u64, b: u64) -> u64 {
    if ((load64(a) ^ load64(b)) | (load64(a + 8) ^ load64(b + 8)) | (load64(a + 16) ^ load64(b + 16)) | (load64(a + 24) ^ load64(b + 24))) == 0 {
        return 1;
    }
    return 0;
}

@total @span(p, 8) fn std_bytes_be64(p: u64) -> u64 {
    return bswap(load64(p));
}

@total @span(p, 8) fn std_bytes_put_be64(p: u64, v: u64) -> u64 {
    store64(p, bswap(v));
    return 8;
}
