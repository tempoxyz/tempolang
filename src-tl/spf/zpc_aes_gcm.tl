// Zone precompiles: AES-256-GCM for encrypted deposits, the tl0 twin of
// tempoxyz/zones crates/precompiles/src/aes_gcm.rs (d62366c5).
//
// Build: crypto/aes.tl crypto/aes_gcm.tl spf/zpc_aes_gcm.tl.
// Pure: charges no gas itself. The caller charges zpc_aes_gcm_gas(ct, aad)
// where Rust calls aes_gcm::charge_gas, after checking
// zpc_aes_gcm_gas_overflows (Rust: TempoPrecompileError::under_overflow).
//
//   zpc_aes_gcm_gas(ct_len, aad_len) -> 1000 + 3 * (ct_len + aad_len)
//       (saturating adds and multiply like the Rust; u64 max on overflow)
//   zpc_aes_gcm_gas_overflows(ct_len, aad_len) -> 1 when the checked_add of
//       the base overflows, else 0
//   zpc_aes_gcm_decrypt(key32, nonce12, ct, ct_len, aad, aad_len, tag16, out)
//       -> 1 with out[0..ct_len] = plaintext, or 0 (Rust: (empty, false));
//       aes-gcm 0.10.3 decrypt_in_place_detached semantics (ag_open).

const ZPC_AES_GCM_BASE_GAS = 1000;
const ZPC_AES_GCM_PER_BYTE_GAS = 3;
const ZPV_U64_MAX = 18446744073709551615;

fn zpv_sat_add(a: u64, b: u64) -> u64 {
    if a > ZPV_U64_MAX - b {
        return ZPV_U64_MAX;
    }
    return a + b;
}

fn zpv_sat_mul(a: u64, b: u64) -> u64 {
    if a != 0 && b > ZPV_U64_MAX / a {
        return ZPV_U64_MAX;
    }
    return a * b;
}

fn zpv_aes_gcm_per_byte(ct_len: u64, aad_len: u64) -> u64 {
    return zpv_sat_mul(ZPC_AES_GCM_PER_BYTE_GAS, zpv_sat_add(ct_len, aad_len));
}

fn zpc_aes_gcm_gas_overflows(ct_len: u64, aad_len: u64) -> u64 {
    return zpv_aes_gcm_per_byte(ct_len, aad_len) > ZPV_U64_MAX - ZPC_AES_GCM_BASE_GAS;
}

fn zpc_aes_gcm_gas(ct_len: u64, aad_len: u64) -> u64 {
    if zpc_aes_gcm_gas_overflows(ct_len, aad_len) == 1 {
        return ZPV_U64_MAX;
    }
    return ZPC_AES_GCM_BASE_GAS + zpv_aes_gcm_per_byte(ct_len, aad_len);
}

fn zpc_aes_gcm_decrypt(key: u64, nonce: u64, ct: u64, ct_len: u64, aad: u64, aad_len: u64, tag: u64, out: u64) -> u64 {
    return ag_open(key, 32, nonce, aad, aad_len, ct, ct_len, tag, out);
}
@legacy;
