// Precompiles 0x01 ecrecover and 0x06/0x07/0x08 bn254 (EIP-196/197, EIP-1108
// gas) over crypto/ecrecover.tl and crypto/bn254.tl. pc_* contract as in
// precompile.tl: return 0 ok / 1 failure, set pc_gas, pc_out, pc_out_len.

var pcb_in: u64;   // arena, 192 bytes
const PCB_B1 = 400;   // Fp2 (3, 0): the G1 curve constant
const PCB_P = 402;    // G1 affine x, y (Fp)
const PCB_Q = 404;    // G2 affine x, y (Fp2)
const PCB_J1 = 410;   // Jacobian points
const PCB_J2 = 416;
const PCB_J3 = 422;
const PCB_A = 428;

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

// G1 point at pcb_in[o..o+64) into Jacobian slot j; 0 when invalid.
fn pcb_g1(o: u64, j: u64) -> u64 {
    let a = pcb_in;
    if bn_fp_from_be(PCB_P, a + o) == 0 || bn_fp_from_be(PCB_P + 1, a + o + 32) == 0 {
        return 0;
    }
    if bn_is_zero(PCB_P) == 1 && bn_is_zero(PCB_P + 1) == 1 {
        bn_pt_set_inf(j);
        return 1;
    }
    bn_copy(j, PCB_P);
    bn_copy(j + 1, BM_ZERO);
    bn_copy(j + 2, PCB_P + 1);
    bn_copy(j + 3, BM_ZERO);
    bn2_copy(j + 4, BM_ONE2);
    return bn_on_curve(j, PCB_B1);
}

fn pcb_out_g1(j: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        store8(pc_out + i, 0);
        i = i + 1;
    }
    pc_out_len = 64;
    if bn_pt_is_inf(j) == 1 {
        return 0;
    }
    bn_pt_affine(PCB_A, j);
    bn_fp_to_be(pc_out, PCB_A);
    bn_fp_to_be(pc_out + 32, PCB_A + 2);
    return 0;
}

fn pcb_setup() -> u64 {
    bn_copy(PCB_B1, BM_THREE);
    bn_copy(PCB_B1 + 1, BM_ZERO);
    return 0;
}

fn pc_bn_add(buf: u64, off: u64, len: u64) -> u64 {
    pcb_setup();
    pcb_load(buf, off, len, 0, 128);
    if pcb_g1(0, PCB_J1) == 0 || pcb_g1(64, PCB_J2) == 0 {
        return 1;
    }
    bn_pt_add(PCB_J3, PCB_J1, PCB_J2);
    pcb_out_g1(PCB_J3);
    return 0;
}

fn pc_bn_mul(buf: u64, off: u64, len: u64) -> u64 {
    pcb_setup();
    pcb_load(buf, off, len, 0, 96);
    if pcb_g1(0, PCB_J1) == 0 {
        return 1;
    }
    let a = pcb_in;
    bn_pt_mul(PCB_J3, PCB_J1, a + 64, 32);
    pcb_out_g1(PCB_J3);
    return 0;
}

fn pc_bn_pairing(buf: u64, off: u64, len: u64) -> u64 {
    pcb_setup();
    bn_pair_begin();
    let a = pcb_in;
    let k = 0;
    while k < len / 192 fuel 1000000 {
        pcb_load(buf, off, len, k * 192, 192);
        if pcb_g1(0, PCB_J1) == 0 {
            return 1;
        }
        // Fp2 is encoded (imaginary, real)
        if bn_fp_from_be(PCB_Q + 1, a + 64) == 0 || bn_fp_from_be(PCB_Q, a + 96) == 0 {
            return 1;
        }
        if bn_fp_from_be(PCB_Q + 3, a + 128) == 0 || bn_fp_from_be(PCB_Q + 2, a + 160) == 0 {
            return 1;
        }
        let qinf = bn2_is_zero(PCB_Q) & bn2_is_zero(PCB_Q + 2);
        if qinf == 0 {
            if bn_on_curve(PCB_Q, BM_B2) == 0 {
                return 1;
            }
            bn2_copy(PCB_J2, PCB_Q);
            bn2_copy(PCB_J2 + 2, PCB_Q + 2);
            bn2_copy(PCB_J2 + 4, BM_ONE2);
            bn_pt_mul(PCB_J3, PCB_J2, bn_rbytes, 32);
            if bn_pt_is_inf(PCB_J3) == 0 {
                return 1;
            }
        }
        if qinf == 0 && bn_pt_is_inf(PCB_J1) == 0 {
            bn_pair_add(PCB_P, PCB_Q);
        }
        k = k + 1;
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(pc_out + i, 0);
        i = i + 1;
    }
    store8(pc_out + 31, bn_pair_check());
    pc_out_len = 32;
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

