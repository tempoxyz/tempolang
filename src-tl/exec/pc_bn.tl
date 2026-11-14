// Precompile 0x01 ecrecover over crypto/ecrecover.tl (0x06-0x08 bn254 call
// crypto/bn254_precompile.tl straight from pc_call). pc_* contract as in
// precompile.tl: return 0 ok / 1 failure, set pc_gas, pc_out, pc_out_len.

@range(140737488355328) var pcb_in: u64;   // arena, 192 bytes

fn pcb_alloc() -> u64 {
    if pcb_in == 0 {
        pcb_in = arena_alloc(192);
    }
    return 0;
}

// pcb_in[0..n) = the input bytes [s, s+n), zero past its end.
fn pcb_load(buf: u64, off: u64, len: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 192 {
        store8(pcb_in + i, pc_in(buf, off, len, s + i));
        i = i + 1;
    }
    return 0;
}

// --- 0x01 ecrecover ---

fn pc_ecrecover(buf: u64, off: u64, len: u64) -> u64 {
    pcb_load(buf, off, len, 0, 128);
    let i = 32;
    while i < 63 fuel 31 {
        if load8(pcb_in + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    let v = load8(pcb_in + 63);
    if v != 27 && v != 28 {
        return 0;
    }
    i = 0;
    while i < 32 fuel 32 {
        ec_in[i] = load8(pcb_in + i);
        ec_in[32 + i] = load8(pcb_in + 64 + i);
        ec_in[64 + i] = load8(pcb_in + 96 + i);
        i = i + 1;
    }
    if ecrecover_address(v) == 0 {
        return 0;
    }
    i = 0;
    while i < 32 fuel 32 {
        if i < 12 {
            store8(pc_out + i, 0);
        } else {
            store8(pc_out + i, ec_addr[i - 12]);
        }
        i = i + 1;
    }
    pc_out_len = 32;
    return 0;
}

@legacy;
