// AES contexts over crypto/aes.tl: several keys at once (aes.tl holds one
// key schedule), CTR mode with a 128-bit big-endian counter (the IV is the
// first counter block, the AES-CTR of devp2p's ECIES and RLPx frames) and
// single-block ECB (RLPx's MAC updates).
//
// Build: crypto/aes.tl crypto/aes_ctr.tl YOURS.tl (+ rt.tl for arena_alloc).
// API (arena addresses):
//   ax_new(key, n, iv) -> ctx    n = 16 or 32; iv 16 bytes (0: all zero)
//   ax_init(ctx, key, n, iv) -> ctx   the same on an existing context
//   ax_ctr(ctx, addr, n)         xor n bytes at addr with the key stream,
//                                continuing where the last call stopped
//   ax_ecb(ctx, src, dst)        dst[0..16] = E_K(src[0..16])
// A context is AX_SIZE bytes: the 120-word fixsliced schedule, the key
// size, the next counter block, 64 bytes of key stream and its position.

const AX_NK = 960;
const AX_CTR = 968;
const AX_KS = 984;
const AX_POS = 1048;
const AX_SIZE = 1056;

var ax_cur: u64;
var ax_blk: [u8; 64];

// Make ctx's schedule aes.tl's current one.
fn ax_load(ctx: u64) -> u64 {
    if ax_cur == ctx {
        return 0;
    }
    let i = 0;
    while i < 120 fuel 120 {
        ae_w[i] = load64(ctx + 8 * i);
        i = i + 1;
    }
    ae_nk = load64(ctx + AX_NK);
    ax_cur = ctx;
    return 0;
}

fn ax_new(key: u64, n: u64, iv: u64) -> u64 {
    return ax_init(arena_alloc(AX_SIZE), key, n, iv);
}

// ax_new on an existing context (a reused connection's).
fn ax_init(ctx: u64, key: u64, n: u64, iv: u64) -> u64 {
    aes_set_key(key, n);
    let i = 0;
    while i < 120 fuel 120 {
        store64(ctx + 8 * i, ae_w[i]);
        i = i + 1;
    }
    store64(ctx + AX_NK, n);
    i = 0;
    while i < 16 fuel 16 {
        let b = 0;
        if iv != 0 {
            b = load8(iv + i);
        }
        store8(ctx + AX_CTR + i, b);
        i = i + 1;
    }
    store64(ctx + AX_POS, 64);
    ax_cur = ctx;
    return ctx;
}

// counter += 1 (big-endian, wrapping).
fn ax_inc(ctx: u64) -> u64 {
    let i = 16;
    let c = 1;
    while i > 0 && c == 1 fuel 16 {
        i = i - 1;
        let v = load8(ctx + AX_CTR + i) + 1;
        store8(ctx + AX_CTR + i, v & 255);
        c = v >> 8;
    }
    return 0;
}

// The next 64 bytes of key stream (four counter blocks).
fn ax_refill(ctx: u64) -> u64 {
    let b = bufaddr(ax_blk);
    let j = 0;
    while j < 4 fuel 4 {
        let i = 0;
        while i < 16 fuel 16 {
            store8(b + 16 * j + i, load8(ctx + AX_CTR + i));
            i = i + 1;
        }
        ax_inc(ctx);
        j = j + 1;
    }
    ax_load(ctx);
    aes_encrypt4(b, ctx + AX_KS);
    store64(ctx + AX_POS, 0);
    return 0;
}

fn ax_ctr(ctx: u64, addr: u64, n: u64) -> u64 {
    let pos = load64(ctx + AX_POS);
    let i = 0;
    while i < n fuel 1099511627776 {
        if pos == 64 {
            ax_refill(ctx);
            pos = 0;
        }
        store8(addr + i, load8(addr + i) ^ load8(ctx + AX_KS + pos));
        pos = pos + 1;
        i = i + 1;
    }
    store64(ctx + AX_POS, pos);
    return 0;
}

fn ax_ecb(ctx: u64, src: u64, dst: u64) -> u64 {
    ax_load(ctx);
    aes_encrypt_block(src, dst);
    return 0;
}
@legacy;
