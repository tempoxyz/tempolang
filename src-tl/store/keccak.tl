// Keccak-256 (the Ethereum variant: padding 0x01 .. 0x80, rate 136 bytes) in
// tl0, for tl-store's trie hashing until the crypto lane's keccak lands.
// Names carry the st_ prefix so this file can sit next to other libraries.
//
// st_keccak256(src, n, dst): hash n bytes at arena address src, write the 32
// byte digest at dst.
//
// To delete: lane/crypto's src-tl/crypto/keccak.tl (keccak256_mem and
// keccak256(src, n, dst), 9489bd1) is not on origin/main yet (checked
// 2026-11-12). Once it lands, switch st_keccak256's callers (mpt.tl,
// state_root.tl, mpt_mem.tl, state.tl, the drivers) to keccak256 and remove
// this file.

var st_ka: [u64; 25];
var st_kb: [u64; 25];
var st_kc: [u64; 5];
var st_krc: [u64; 24];
var st_krot: [u64; 25];
var st_kready: u64;

fn st_kinit() -> u64 {
    st_krc[0] = 0x0000000000000001;
    st_krc[1] = 0x0000000000008082;
    st_krc[2] = 0x800000000000808A;
    st_krc[3] = 0x8000000080008000;
    st_krc[4] = 0x000000000000808B;
    st_krc[5] = 0x0000000080000001;
    st_krc[6] = 0x8000000080008081;
    st_krc[7] = 0x8000000000008009;
    st_krc[8] = 0x000000000000008A;
    st_krc[9] = 0x0000000000000088;
    st_krc[10] = 0x0000000080008009;
    st_krc[11] = 0x000000008000000A;
    st_krc[12] = 0x000000008000808B;
    st_krc[13] = 0x800000000000008B;
    st_krc[14] = 0x8000000000008089;
    st_krc[15] = 0x8000000000008003;
    st_krc[16] = 0x8000000000008002;
    st_krc[17] = 0x8000000000000080;
    st_krc[18] = 0x000000000000800A;
    st_krc[19] = 0x800000008000000A;
    st_krc[20] = 0x8000000080008081;
    st_krc[21] = 0x8000000000008080;
    st_krc[22] = 0x0000000080000001;
    st_krc[23] = 0x8000000080008008;
    // rotation offsets r[x + 5y]
    st_krot[0] = 0;   st_krot[1] = 1;   st_krot[2] = 62;  st_krot[3] = 28;  st_krot[4] = 27;
    st_krot[5] = 36;  st_krot[6] = 44;  st_krot[7] = 6;   st_krot[8] = 55;  st_krot[9] = 20;
    st_krot[10] = 3;  st_krot[11] = 10; st_krot[12] = 43; st_krot[13] = 25; st_krot[14] = 39;
    st_krot[15] = 41; st_krot[16] = 45; st_krot[17] = 15; st_krot[18] = 21; st_krot[19] = 8;
    st_krot[20] = 18; st_krot[21] = 2;  st_krot[22] = 61; st_krot[23] = 56; st_krot[24] = 14;
    st_kready = 1;
    return 0;
}

fn st_rotl(x: u64, n: u64) -> u64 {
    if n == 0 {
        return x;
    }
    return (x << n) | (x >> (64 - n));
}

// The readable round loop (FIPS 202 steps); st_kperm below is its unrolled
// form, and drivers/keccak_test.tl requires both to agree.
fn st_kperm_ref() -> u64 {
    let r = 0;
    while r < 24 fuel 24 {
        let x = 0;
        while x < 5 fuel 5 {
            st_kc[x] = st_ka[x] ^ st_ka[x + 5] ^ st_ka[x + 10] ^ st_ka[x + 15] ^ st_ka[x + 20];
            x = x + 1;
        }
        x = 0;
        while x < 5 fuel 5 {
            let d = st_kc[(x + 4) % 5] ^ st_rotl(st_kc[(x + 1) % 5], 1);
            let y = 0;
            while y < 25 fuel 5 {
                st_ka[x + y] = st_ka[x + y] ^ d;
                y = y + 5;
            }
            x = x + 1;
        }
        // rho and pi: B[y, 2x + 3y] = rotl(A[x, y], r[x, y])
        x = 0;
        while x < 5 fuel 5 {
            let y = 0;
            while y < 5 fuel 5 {
                st_kb[y + 5 * ((2 * x + 3 * y) % 5)] = st_rotl(st_ka[x + 5 * y], st_krot[x + 5 * y]);
                y = y + 1;
            }
            x = x + 1;
        }
        // chi
        let y = 0;
        while y < 25 fuel 5 {
            x = 0;
            while x < 5 fuel 5 {
                st_ka[x + y] = st_kb[x + y] ^ ((st_kb[(x + 1) % 5 + y] ^ 0xFFFFFFFFFFFFFFFF) & st_kb[(x + 2) % 5 + y]);
                x = x + 1;
            }
            y = y + 5;
        }
        st_ka[0] = st_ka[0] ^ st_krc[r];
        r = r + 1;
    }
    return 0;
}

// Keccak-f[1600] over 25 locals, generated from the round definition in
// st_kperm_ref (theta, rho and pi, chi, iota with constant indices and
// rotations); drivers/trie.tl's vectors and keccak_test check it against
// st_kperm_ref. About 7x faster than the loop form under tl0.
fn st_kperm() -> u64 {
    let a0 = st_ka[0];
    let a1 = st_ka[1];
    let a2 = st_ka[2];
    let a3 = st_ka[3];
    let a4 = st_ka[4];
    let a5 = st_ka[5];
    let a6 = st_ka[6];
    let a7 = st_ka[7];
    let a8 = st_ka[8];
    let a9 = st_ka[9];
    let a10 = st_ka[10];
    let a11 = st_ka[11];
    let a12 = st_ka[12];
    let a13 = st_ka[13];
    let a14 = st_ka[14];
    let a15 = st_ka[15];
    let a16 = st_ka[16];
    let a17 = st_ka[17];
    let a18 = st_ka[18];
    let a19 = st_ka[19];
    let a20 = st_ka[20];
    let a21 = st_ka[21];
    let a22 = st_ka[22];
    let a23 = st_ka[23];
    let a24 = st_ka[24];
    let c0 = 0;
    let c1 = 0;
    let c2 = 0;
    let c3 = 0;
    let c4 = 0;
    let d0 = 0;
    let d1 = 0;
    let d2 = 0;
    let d3 = 0;
    let d4 = 0;
    let b0 = 0;
    let b1 = 0;
    let b2 = 0;
    let b3 = 0;
    let b4 = 0;
    let b5 = 0;
    let b6 = 0;
    let b7 = 0;
    let b8 = 0;
    let b9 = 0;
    let b10 = 0;
    let b11 = 0;
    let b12 = 0;
    let b13 = 0;
    let b14 = 0;
    let b15 = 0;
    let b16 = 0;
    let b17 = 0;
    let b18 = 0;
    let b19 = 0;
    let b20 = 0;
    let b21 = 0;
    let b22 = 0;
    let b23 = 0;
    let b24 = 0;
    let r = 0;
    while r < 24 fuel 24 {
        c0 = a0 ^ a5 ^ a10 ^ a15 ^ a20;
        c1 = a1 ^ a6 ^ a11 ^ a16 ^ a21;
        c2 = a2 ^ a7 ^ a12 ^ a17 ^ a22;
        c3 = a3 ^ a8 ^ a13 ^ a18 ^ a23;
        c4 = a4 ^ a9 ^ a14 ^ a19 ^ a24;
        d0 = c4 ^ ((c1 << 1) | (c1 >> 63));
        d1 = c0 ^ ((c2 << 1) | (c2 >> 63));
        d2 = c1 ^ ((c3 << 1) | (c3 >> 63));
        d3 = c2 ^ ((c4 << 1) | (c4 >> 63));
        d4 = c3 ^ ((c0 << 1) | (c0 >> 63));
        a0 = a0 ^ d0;
        a1 = a1 ^ d1;
        a2 = a2 ^ d2;
        a3 = a3 ^ d3;
        a4 = a4 ^ d4;
        a5 = a5 ^ d0;
        a6 = a6 ^ d1;
        a7 = a7 ^ d2;
        a8 = a8 ^ d3;
        a9 = a9 ^ d4;
        a10 = a10 ^ d0;
        a11 = a11 ^ d1;
        a12 = a12 ^ d2;
        a13 = a13 ^ d3;
        a14 = a14 ^ d4;
        a15 = a15 ^ d0;
        a16 = a16 ^ d1;
        a17 = a17 ^ d2;
        a18 = a18 ^ d3;
        a19 = a19 ^ d4;
        a20 = a20 ^ d0;
        a21 = a21 ^ d1;
        a22 = a22 ^ d2;
        a23 = a23 ^ d3;
        a24 = a24 ^ d4;
        b0 = a0;
        b16 = ((a5 << 36) | (a5 >> 28));
        b7 = ((a10 << 3) | (a10 >> 61));
        b23 = ((a15 << 41) | (a15 >> 23));
        b14 = ((a20 << 18) | (a20 >> 46));
        b10 = ((a1 << 1) | (a1 >> 63));
        b1 = ((a6 << 44) | (a6 >> 20));
        b17 = ((a11 << 10) | (a11 >> 54));
        b8 = ((a16 << 45) | (a16 >> 19));
        b24 = ((a21 << 2) | (a21 >> 62));
        b20 = ((a2 << 62) | (a2 >> 2));
        b11 = ((a7 << 6) | (a7 >> 58));
        b2 = ((a12 << 43) | (a12 >> 21));
        b18 = ((a17 << 15) | (a17 >> 49));
        b9 = ((a22 << 61) | (a22 >> 3));
        b5 = ((a3 << 28) | (a3 >> 36));
        b21 = ((a8 << 55) | (a8 >> 9));
        b12 = ((a13 << 25) | (a13 >> 39));
        b3 = ((a18 << 21) | (a18 >> 43));
        b19 = ((a23 << 56) | (a23 >> 8));
        b15 = ((a4 << 27) | (a4 >> 37));
        b6 = ((a9 << 20) | (a9 >> 44));
        b22 = ((a14 << 39) | (a14 >> 25));
        b13 = ((a19 << 8) | (a19 >> 56));
        b4 = ((a24 << 14) | (a24 >> 50));
        a0 = b0 ^ ((b1 ^ 0xFFFFFFFFFFFFFFFF) & b2);
        a1 = b1 ^ ((b2 ^ 0xFFFFFFFFFFFFFFFF) & b3);
        a2 = b2 ^ ((b3 ^ 0xFFFFFFFFFFFFFFFF) & b4);
        a3 = b3 ^ ((b4 ^ 0xFFFFFFFFFFFFFFFF) & b0);
        a4 = b4 ^ ((b0 ^ 0xFFFFFFFFFFFFFFFF) & b1);
        a5 = b5 ^ ((b6 ^ 0xFFFFFFFFFFFFFFFF) & b7);
        a6 = b6 ^ ((b7 ^ 0xFFFFFFFFFFFFFFFF) & b8);
        a7 = b7 ^ ((b8 ^ 0xFFFFFFFFFFFFFFFF) & b9);
        a8 = b8 ^ ((b9 ^ 0xFFFFFFFFFFFFFFFF) & b5);
        a9 = b9 ^ ((b5 ^ 0xFFFFFFFFFFFFFFFF) & b6);
        a10 = b10 ^ ((b11 ^ 0xFFFFFFFFFFFFFFFF) & b12);
        a11 = b11 ^ ((b12 ^ 0xFFFFFFFFFFFFFFFF) & b13);
        a12 = b12 ^ ((b13 ^ 0xFFFFFFFFFFFFFFFF) & b14);
        a13 = b13 ^ ((b14 ^ 0xFFFFFFFFFFFFFFFF) & b10);
        a14 = b14 ^ ((b10 ^ 0xFFFFFFFFFFFFFFFF) & b11);
        a15 = b15 ^ ((b16 ^ 0xFFFFFFFFFFFFFFFF) & b17);
        a16 = b16 ^ ((b17 ^ 0xFFFFFFFFFFFFFFFF) & b18);
        a17 = b17 ^ ((b18 ^ 0xFFFFFFFFFFFFFFFF) & b19);
        a18 = b18 ^ ((b19 ^ 0xFFFFFFFFFFFFFFFF) & b15);
        a19 = b19 ^ ((b15 ^ 0xFFFFFFFFFFFFFFFF) & b16);
        a20 = b20 ^ ((b21 ^ 0xFFFFFFFFFFFFFFFF) & b22);
        a21 = b21 ^ ((b22 ^ 0xFFFFFFFFFFFFFFFF) & b23);
        a22 = b22 ^ ((b23 ^ 0xFFFFFFFFFFFFFFFF) & b24);
        a23 = b23 ^ ((b24 ^ 0xFFFFFFFFFFFFFFFF) & b20);
        a24 = b24 ^ ((b20 ^ 0xFFFFFFFFFFFFFFFF) & b21);
        a0 = a0 ^ st_krc[r];
        r = r + 1;
    }
    st_ka[0] = a0;
    st_ka[1] = a1;
    st_ka[2] = a2;
    st_ka[3] = a3;
    st_ka[4] = a4;
    st_ka[5] = a5;
    st_ka[6] = a6;
    st_ka[7] = a7;
    st_ka[8] = a8;
    st_ka[9] = a9;
    st_ka[10] = a10;
    st_ka[11] = a11;
    st_ka[12] = a12;
    st_ka[13] = a13;
    st_ka[14] = a14;
    st_ka[15] = a15;
    st_ka[16] = a16;
    st_ka[17] = a17;
    st_ka[18] = a18;
    st_ka[19] = a19;
    st_ka[20] = a20;
    st_ka[21] = a21;
    st_ka[22] = a22;
    st_ka[23] = a23;
    st_ka[24] = a24;
    return 0;
}

var st_kpad: u64;
var st_kuse_ref: u64;

fn st_kpermute() -> u64 {
    if st_kuse_ref == 1 {
        return st_kperm_ref();
    }
    return st_kperm();
}

fn st_keccak256(src: u64, n: u64, dst: u64) -> u64 {
    if st_kready == 0 {
        st_kinit();
        st_kpad = arena_alloc(136);
    }
    let i = 0;
    while i < 25 fuel 25 {
        st_ka[i] = 0;
        i = i + 1;
    }
    let off = 0;
    while n - off >= 136 fuel 1099511627776 {
        i = 0;
        while i < 17 fuel 17 {
            st_ka[i] = st_ka[i] ^ load64(src + off + 8 * i);
            i = i + 1;
        }
        st_kpermute();
        off = off + 136;
    }
    // the last partial block, padded 0x01 .. 0x80, in st_kpad
    let rem = n - off;
    let w = rem / 8;
    i = 0;
    while i < 17 fuel 17 {
        let v = 0;
        if i < w {
            v = load64(src + off + 8 * i);
        }
        store64(st_kpad + 8 * i, v);
        i = i + 1;
    }
    let j = 8 * w;
    while j < rem fuel 8 {
        store8(st_kpad + j, load8(src + off + j));
        j = j + 1;
    }
    store8(st_kpad + rem, 0x01);
    store8(st_kpad + 135, load8(st_kpad + 135) ^ 0x80);
    i = 0;
    while i < 17 fuel 17 {
        st_ka[i] = st_ka[i] ^ load64(st_kpad + 8 * i);
        i = i + 1;
    }
    st_kpermute();
    i = 0;
    while i < 4 fuel 4 {
        store64(dst + 8 * i, st_ka[i]);
        i = i + 1;
    }
    return 0;
}
