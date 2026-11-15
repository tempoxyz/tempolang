// SPF helpers over the shared strict RLP decoder (src-tl/rlp.tl): memory
// helpers, U256 RLP, and a 32-byte-key hash map. Prefixes srlp_ (RLP and
// memory) and shm_ (hash map). Pure: allocates only with arena_alloc.
// Build after rt.tl, crypto/keccak.tl, crypto/keccak_f.tl and rlp.tl.

// ---- memory ----

fn srlp_cpy(dst: u64, src: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 1099511627776 {
        store64(dst + i, load64(src + i));
        i = i + 8;
    }
    while i < n fuel 8 {
        store8(dst + i, load8(src + i));
        i = i + 1;
    }
    return n;
}

fn srlp_zero(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, 0);
        i = i + 1;
    }
    return 0;
}

// 1 when a[0..n) == b[0..n).
fn srlp_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i + 8 <= n fuel 1099511627776 {
        if load64(a + i) != load64(b + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < n fuel 8 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn srlp_iszero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// A fresh zeroed copy of a[0..n) (n may be 0).
fn srlp_dup(a: u64, n: u64) -> u64 {
    let p = arena_alloc(n + 8);
    srlp_cpy(p, a, n);
    return p;
}

// Little-endian u64 at p (the SPFW integer encoding).
fn srlp_le64(p: u64) -> u64 {
    return load64(p);
}

// Big-endian u64 stored at p as 8 bytes.
fn srlp_put_be64(p: u64, v: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        store8(p + i, (v >> (8 * (7 - i))) & 0xff);
        i = i + 1;
    }
    return 8;
}

// 32-byte big-endian word holding the u64 v.
fn srlp_w32_u64(p: u64, v: u64) -> u64 {
    srlp_zero(p, 24);
    srlp_put_be64(p + 24, v);
    return 0;
}

// The low 64 bits of a 32-byte big-endian word.
fn srlp_w32_low(p: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(p + i);
        i = i + 1;
    }
    return v;
}

// ---- RLP ----

// A canonical U256 at p (items end by lim), stored big-endian at out32.
// Mirrors ruint's Decodable: a string of at most 32 bytes, no leading zero
// byte (the empty string is zero). rd_end is the next item.
fn srlp_u256(p: u64, lim: u64, out32: u64) -> u64 {
    let e = rlp_uint(p, lim, 32);
    if e != 0 {
        return e;
    }
    srlp_zero(out32, 32);
    srlp_cpy(out32 + 32 - rd_len, rd_off, rd_len);
    return 0;
}

// Encoded length of the U256 at src32 (big-endian, leading zeros dropped).
fn srlp_u256_len(src32: u64) -> u64 {
    let s = 0;
    while s < 32 fuel 32 {
        if load8(src32 + s) != 0 {
            break;
        }
        s = s + 1;
    }
    let n = 32 - s;
    if n == 0 {
        return 1;
    }
    if n == 1 && load8(src32 + 31) < 0x80 {
        return 1;
    }
    return 1 + n;
}

// The U256 at src32 written at buf[off..] (buf[0..cap) the span); returns its length.
fn srlp_put_u256(buf: u64, cap: u64, off: u64, src32: u64) -> u64 {
    return rlp_put_uint_be_s(buf, cap, off, src32, 32);
}

fn srlp_u64_len(v: u64) -> u64 {
    if v < 0x80 {
        return 1;
    }
    return 1 + rlp_be_len(v);
}

fn srlp_bytes_len(src: u64, n: u64) -> u64 {
    if n == 1 && load8(src) < 0x80 {
        return 1;
    }
    return rlp_put_hdr_len(n) + n;
}

// ---- hash map: 32-byte key -> two u64 values ----
// A handle is the address of one word holding the table; the table grows
// by rehashing. Table: [cap, count] then cap entries of 56 bytes:
// used 0..8, v1 8..16, v2 16..24, key 24..56.

const SHM_E = 56;

fn shm_key_hash(k: u64) -> u64 {
    return load64(k) ^ load64(k + 8) ^ load64(k + 16);
}

fn shm_alloc_table(cap: u64) -> u64 {
    let t = arena_alloc(16 + SHM_E * cap);
    store64(t, cap);
    store64(t + 8, 0);
    return t;
}

// A new map handle sized for about n keys.
fn shm_new(n: u64) -> u64 {
    let cap = 16;
    while cap < 2 * n + 16 fuel 64 {
        cap = cap * 2;
    }
    let h = arena_alloc(8);
    store64(h, shm_alloc_table(cap));
    return h;
}

fn shm_count(h: u64) -> u64 {
    return load64(load64(h) + 8);
}

// The entry for key k, or 0.
fn shm_find(h: u64, k: u64) -> u64 {
    let t = load64(h);
    let cap = load64(t);
    let i = shm_key_hash(k) & (cap - 1);
    let n = 0;
    while n < cap fuel 1099511627776 {
        let e = t + 16 + SHM_E * i;
        if load64(e) == 0 {
            return 0;
        }
        if srlp_eq(e + 24, k, 32) == 1 {
            return e;
        }
        i = (i + 1) & (cap - 1);
        n = n + 1;
    }
    return 0;
}

var shm_was_new: u64;

fn shm_put_raw(t: u64, k: u64) -> u64 {
    let cap = load64(t);
    let i = shm_key_hash(k) & (cap - 1);
    while 1 fuel 1099511627776 {
        let e = t + 16 + SHM_E * i;
        if load64(e) == 0 {
            store64(e, 1);
            srlp_cpy(e + 24, k, 32);
            store64(t + 8, load64(t + 8) + 1);
            shm_was_new = 1;
            return e;
        }
        if srlp_eq(e + 24, k, 32) == 1 {
            shm_was_new = 0;
            return e;
        }
        i = (i + 1) & (cap - 1);
    }
    return 0;
}

// The entry for key k, created (values 0) when missing; shm_was_new says which.
fn shm_insert(h: u64, k: u64) -> u64 {
    let t = load64(h);
    let cap = load64(t);
    if 2 * (load64(t + 8) + 1) > cap {
        let nt = shm_alloc_table(cap * 2);
        let i = 0;
        while i < cap fuel 1099511627776 {
            let e = t + 16 + SHM_E * i;
            if load64(e) != 0 {
                let ne = shm_put_raw(nt, e + 24);
                store64(ne + 8, load64(e + 8));
                store64(ne + 16, load64(e + 16));
            }
            i = i + 1;
        }
        store64(h, nt);
        t = nt;
    }
    return shm_put_raw(t, k);
}

// Entry i of the table (0 when unused), for iteration: 0 <= i < shm_cap(h).
fn shm_cap(h: u64) -> u64 {
    return load64(load64(h));
}

fn shm_entry(h: u64, i: u64) -> u64 {
    let t = load64(h);
    let e = t + 16 + SHM_E * i;
    if load64(e) == 0 {
        return 0;
    }
    return e;
}
@legacy;
