// keccak-256 in tl0 (node glue's local copy until the crypto lane's lands;
// same interface): keccak256(src, n, dst) hashes the n bytes at arena
// address src and writes 32 bytes to dst. Keccak-f[1600] with the
// tiny-keccak loop structure; rotations are shift pairs (tl0 shifts drop bits).

var kst: [u64; 25];
var kbc: [u64; 5];
var krc: [u64; 24];
var krotc: [u64; 24];
var kpiln: [u64; 24];
var k_ready: u64;
const KMAX = 18446744073709551615;

fn k_init() -> u64 {
    krc[0] = 0x0000000000000001; krc[1] = 0x0000000000008082;
    krc[2] = 0x800000000000808A; krc[3] = 0x8000000080008000;
    krc[4] = 0x000000000000808B; krc[5] = 0x0000000080000001;
    krc[6] = 0x8000000080008081; krc[7] = 0x8000000000008009;
    krc[8] = 0x000000000000008A; krc[9] = 0x0000000000000088;
    krc[10] = 0x0000000080008009; krc[11] = 0x000000008000000A;
    krc[12] = 0x000000008000808B; krc[13] = 0x800000000000008B;
    krc[14] = 0x8000000000008089; krc[15] = 0x8000000000008003;
    krc[16] = 0x8000000000008002; krc[17] = 0x8000000000000080;
    krc[18] = 0x000000000000800A; krc[19] = 0x800000008000000A;
    krc[20] = 0x8000000080008081; krc[21] = 0x8000000000008080;
    krc[22] = 0x0000000080000001; krc[23] = 0x8000000080008008;
    krotc[0] = 1; krotc[1] = 3; krotc[2] = 6; krotc[3] = 10; krotc[4] = 15; krotc[5] = 21;
    krotc[6] = 28; krotc[7] = 36; krotc[8] = 45; krotc[9] = 55; krotc[10] = 2; krotc[11] = 14;
    krotc[12] = 27; krotc[13] = 41; krotc[14] = 56; krotc[15] = 8; krotc[16] = 25; krotc[17] = 43;
    krotc[18] = 62; krotc[19] = 18; krotc[20] = 39; krotc[21] = 61; krotc[22] = 20; krotc[23] = 44;
    kpiln[0] = 10; kpiln[1] = 7; kpiln[2] = 11; kpiln[3] = 17; kpiln[4] = 18; kpiln[5] = 3;
    kpiln[6] = 5; kpiln[7] = 16; kpiln[8] = 8; kpiln[9] = 21; kpiln[10] = 24; kpiln[11] = 4;
    kpiln[12] = 15; kpiln[13] = 23; kpiln[14] = 19; kpiln[15] = 13; kpiln[16] = 12; kpiln[17] = 2;
    kpiln[18] = 20; kpiln[19] = 14; kpiln[20] = 22; kpiln[21] = 9; kpiln[22] = 6; kpiln[23] = 1;
    k_ready = 1;
    return 0;
}

fn rotl64(x: u64, n: u64) -> u64 {
    if n == 0 {
        return x;
    }
    return (x << n) | (x >> (64 - n));
}

fn keccak_f() -> u64 {
    let round = 0;
    while round < 24 fuel 24 {
        let i = 0;
        while i < 5 fuel 5 {
            kbc[i] = kst[i] ^ kst[i + 5] ^ kst[i + 10] ^ kst[i + 15] ^ kst[i + 20];
            i = i + 1;
        }
        i = 0;
        while i < 5 fuel 5 {
            let t = kbc[(i + 4) % 5] ^ rotl64(kbc[(i + 1) % 5], 1);
            let j = 0;
            while j < 25 fuel 5 {
                kst[j + i] = kst[j + i] ^ t;
                j = j + 5;
            }
            i = i + 1;
        }
        let t2 = kst[1];
        i = 0;
        while i < 24 fuel 24 {
            let j2 = kpiln[i];
            let b0 = kst[j2];
            kst[j2] = rotl64(t2, krotc[i]);
            t2 = b0;
            i = i + 1;
        }
        let j3 = 0;
        while j3 < 25 fuel 5 {
            i = 0;
            while i < 5 fuel 5 {
                kbc[i] = kst[j3 + i];
                i = i + 1;
            }
            i = 0;
            while i < 5 fuel 5 {
                kst[j3 + i] = kst[j3 + i] ^ ((kbc[(i + 1) % 5] ^ KMAX) & kbc[(i + 2) % 5]);
                i = i + 1;
            }
            j3 = j3 + 5;
        }
        kst[0] = kst[0] ^ krc[round];
        round = round + 1;
    }
    return 0;
}

// XOR byte b into the state at byte position pos (< 136).
fn k_xor_byte(pos: u64, b: u64) -> u64 {
    let w = pos / 8;
    kst[w] = kst[w] ^ (b << ((pos % 8) * 8));
    return 0;
}

@total fn keccak256(src: u64, n: u64, dst: u64) -> u64 {
    if k_ready == 0 {
        k_init();
    }
    let i = 0;
    while i < 25 fuel 25 {
        kst[i] = 0;
        i = i + 1;
    }
    let off = 0;
    while n - off >= 136 fuel 1000000000 {
        let w = 0;
        while w < 17 fuel 17 {
            let v = 0;
            let k = 8;
            while k > 0 fuel 8 {
                k = k - 1;
                v = (v << 8) | load8(src + off + w * 8 + k);
            }
            kst[w] = kst[w] ^ v;
            w = w + 1;
        }
        keccak_f();
        off = off + 136;
    }
    let r = 0;
    while off + r < n fuel 136 {
        k_xor_byte(r, load8(src + off + r));
        r = r + 1;
    }
    k_xor_byte(r, 0x01);
    k_xor_byte(135, 0x80);
    keccak_f();
    i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (kst[i / 8] >> ((i % 8) * 8)) & 255);
        i = i + 1;
    }
    return 0;
}
@legacy;
