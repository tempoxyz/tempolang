// tl-exec precompiles: pc_call(n, buf, off, len, gas) for the precompile
// at address n. Returns 0 on success, 1 on failure (all forwarded gas is
// consumed, no output), 2 when not implemented here yet (the caller sets
// evm_unsupported). Sets pc_gas (gas used) and pc_out / pc_out_len.
// Gas rules and input framing live here; the cryptography is the crypto
// lane's: 0x01 ecrecover (pc_bn.tl over crypto/ecrecover.tl), 0x02 sha256
// (pc_jit.tl / crypto/x86_jit.tl / crypto/sha256.tl), 0x03 crypto/
// ripemd160.tl, 0x04 identity, 0x05 modexp (pc_modexp.tl), 0x06-0x08
// crypto/bn254_precompile.tl, 0x09 crypto/blake2f.tl (b2f_jit from
// crypto/x86_jit.tl), 0x0a KZG (pc_kzg.tl), 0x0b-0x11 BLS12-381 (pc_bls.tl),
// 0x100 P256VERIFY (pc_p256.tl over crypto/p256.tl).

const PC_OUT_CAP = 1048576;

var pc_gas: Gas;
@range(140737488355328) var pc_out: u64;
var pc_out_len: u64;
var pc_ready: u64;
var pc_fork: u64;
var pc_h: [u64; 8];
@range(140737488355328) var pc_blk: u64;

fn pc_init() -> u64 {
    if pc_ready == 1 {
        return 0;
    }
    pc_ready = 1;
    pc_out = arena_alloc(PC_OUT_CAP);
    pc_blk = arena_alloc(256);
    pc_memo_buf = arena_alloc(PC_MEMO_CAP + 8);
    return 0;
}

// Highest precompile address of the fork.
// Also records the fork for pc_call (callers ask pc_count(fork) before
// calling a precompile).
@total fn pc_count(fork: u64) -> u64 {
    pc_fork = fork;
    if fork >= FORK_PRAGUE {
        return 17;
    }
    return 10;
}

// 1 if address n (low word of an address with zero upper words) is a
// precompile in the fork: 1..pc_count(fork), plus 0x100 P256VERIFY from Osaka.
@total fn pc_is_precompile(n: u64, fork: u64) -> u64 {
    let c = pc_count(fork);
    if n >= 1 && n <= c {
        return 1;
    }
    return n == 256 && fork >= FORK_OSAKA;
}

@total fn pc_words(n: u64) -> u64 {
    let q = n / 32;
    if n % 32 != 0 {
        q = q + 1;
    }
    return q;
}

// The byte i of the input, zero past its end.
fn pc_in(buf: u64, off: u64, len: u64, i: u64) -> u64 {
    if i < len {
        return load8(buf + off + i);
    }
    return 0;
}

// --- sha256 (pc_jit.tl: SHA-NI, else crypto/x86_jit.tl generated code, else crypto/sha256.tl) ---

// Fills the 64-byte block k of the padded message (big-endian bit length).
fn pc_pad_block(buf: u64, off: u64, len: u64, k: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        let p = k * 64 + i;
        let v = 0;
        if p < len {
            v = load8(buf + off + p);
        } else if p == len {
            v = 0x80;
        }
        store8(pc_blk + i, v);
        i = i + 1;
    }
    return 0;
}

fn pc_put_len(k: u64, len: u64, nblocks: u64) -> u64 {
    if k + 1 == nblocks {
        let bits = len * 8;
        let i = 0;
        while i < 8 fuel 8 {
            store8(pc_blk + 63 - i, (bits >> (8 * i)) & 255);
            i = i + 1;
        }
    }
    return 0;
}

fn pc_sha256(buf: u64, off: u64, len: u64, out: u64) -> u64 {
    if pc_jit_mode == 2 {
        return sha256_to(buf + off, len, out);
    }
    pc_h[0] = 1779033703;
    pc_h[1] = 3144134277;
    pc_h[2] = 1013904242;
    pc_h[3] = 2773480762;
    pc_h[4] = 1359893119;
    pc_h[5] = 2600822924;
    pc_h[6] = 528734635;
    pc_h[7] = 1541459225;
    let nblocks = (len + 9 + 63) / 64;
    let nf = len / 64;
    pc_sha_blocks(buf + off, nf);
    let k = nf;
    while k < nblocks fuel 2 {
        pc_pad_block(buf, off, len, k);
        pc_put_len(k, len, nblocks);
        pc_sha_blocks(pc_blk, 1);
        k = k + 1;
    }
    let i = 0;
    while i < 8 fuel 8 {
        store8(out + 4 * i, pc_h[i] >> 24);
        store8(out + 4 * i + 1, (pc_h[i] >> 16) & 255);
        store8(out + 4 * i + 2, (pc_h[i] >> 8) & 255);
        store8(out + 4 * i + 3, pc_h[i] & 255);
        i = i + 1;
    }
    return 0;
}

// --- one-entry memo for the hash precompiles (pure functions; a contract
// hashing the same buffer in a loop pays the hash once) ---

const PC_MEMO_CAP = 1048576;
@range(140737488355328) var pc_memo_buf: u64;
var pc_memo_n: u64;
var pc_memo_len: u64;
var pc_memo_out: [u64; 4];

// 1 and pc_out = the cached digest when (n, input) matches the last hash.
fn pc_memo_hit(n: u64, p: u64, len: u64) -> u64 {
    if pc_memo_n != n || pc_memo_len != len || pc_memo_buf == 0 {
        return 0;
    }
    let i = 0;
    while i + 8 <= len fuel PC_MEMO_CAP {
        if load64(p + i) != load64(pc_memo_buf + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < len fuel 8 {
        if load8(p + i) != load8(pc_memo_buf + i) {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        store64(pc_out + 8 * i, pc_memo_out[i]);
        i = i + 1;
    }
    return 1;
}

fn pc_memo_put(n: u64, p: u64, len: u64) -> u64 {
    if len > PC_MEMO_CAP {
        pc_memo_n = 0;
        return 0;
    }
    let i = 0;
    while i + 8 <= len fuel PC_MEMO_CAP {
        store64(pc_memo_buf + i, load64(p + i));
        i = i + 8;
    }
    while i < len fuel 8 {
        store8(pc_memo_buf + i, load8(p + i));
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        pc_memo_out[i] = load64(pc_out + 8 * i);
        i = i + 1;
    }
    pc_memo_n = n;
    pc_memo_len = len;
    return 0;
}

// --- dispatch ---

fn pc_call(n: u64, buf: u64, off: u64, len: u64, gas: Gas) -> u64 {
    pc_gas = 0;
    pc_out_len = 0;
    if n == 2 || n == 3 || n == 4 {
        let base = 15;
        let per = 3;
        if n == 2 {
            base = 60;
            per = 12;
        } else if n == 3 {
            base = 600;
            per = 120;
        }
        let cost = base + per * pc_words(len);
        if cost > gas {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        if n == 4 {
            if len > PC_OUT_CAP {
                return 2;
            }
            let i = 0;
            while i < len fuel PC_OUT_CAP {
                store8(pc_out + i, load8(buf + off + i));
                i = i + 1;
            }
            pc_out_len = len;
        } else if pc_memo_hit(n, buf + off, len) == 1 {
            pc_out_len = 32;
        } else {
            if n == 2 {
                pc_sha256(buf, off, len, pc_out);
            } else {
                ripemd160_precompile(buf + off, len, pc_out);
            }
            pc_out_len = 32;
            pc_memo_put(n, buf + off, len);
        }
        return 0;
    }
    if n == 1 || n == 6 || n == 7 || n == 8 {
        let cost = 3000;
        if n == 6 {
            cost = 150;
        } else if n == 7 {
            cost = 6000;
        } else if n == 8 {
            cost = 45000 + 34000 * (len / 192);
        }
        if cost > gas || len > 192 * 100000 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        let st = 0;
        if n == 1 {
            st = pc_ecrecover(buf, off, len);
        } else {
            if n == 6 {
                pc_out_len = bn254_add_precompile(buf + off, len, pc_out);
            } else if n == 7 {
                pc_out_len = bn254_mul_precompile(buf + off, len, pc_out);
            } else {
                pc_out_len = bn254_pairing_precompile(buf + off, len, pc_out);
            }
            if pc_out_len == 0 {
                st = 1;
            }
        }
        if st != 0 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n == 5 {
        let st = pc_modexp(buf, off, len, gas);
        if st == 1 {
            pc_out_len = 0;
        }
        return st;
    }
    if n == 10 {
        if gas < 50000 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = 50000;
        let st = pc_kzg(buf, off, len);
        if st != 0 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n >= 11 && n <= 17 {
        let cost = pc_bls_gas(n, len);
        if cost > gas {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        let st = pc_bls(n, buf, off, len);
        if st == 1 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n == 256 {
        if gas < 6900 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = 6900;
        return pc_p256(buf, off, len);
    }
    if n == 9 {
        // EIP-152: gas = rounds (the BE u32 at in[0..4]), charged only for
        // well-formed input; crypto/blake2f.tl checks the length and flag.
        let p = buf + off;
        let bad = 1;
        let rounds = 0;
        if len == 213 {
            rounds = (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3);
            if load8(p + 212) <= 1 && rounds <= gas {
                bad = 0;
            }
        }
        if bad == 1 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = rounds;
        pc_out_len = blake2f_precompile(p, len, pc_out);
        return 0;
    }
    return 2;
}
@legacy;
