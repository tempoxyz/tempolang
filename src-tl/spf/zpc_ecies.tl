// Zone precompiles: the ECIES helpers the native ZoneInbox / ZoneOutbox
// and the read-privacy checks use, the tl0 twin of tempoxyz/zones
// crates/precompiles/src/ecies.rs and privacy.rs (d62366c5). Only the
// consensus side is here: the sequencer-side encryption, proof generation
// and decryption with private keys never run inside prove_zone_batch.
//
// Build: crypto/sha256.tl crypto/hmac_sha256.tl crypto/keccak.tl
// crypto/keccak_f.tl crypto/secp256k1.tl crypto/aes.tl crypto/aes_gcm.tl
// spf/zpc_aes_gcm.tl spf/zpc_chaum_pedersen.tl spf/zpc_ecies.tl. Pure.
//
//   zpc_hmac_sha256(key, klen, msg, n, out32)           ecies::hmac_sha256
//   zpc_hkdf_sha256(ikm32, salt, salt_n, info, info_n, out32)
//       ecies::hkdf_sha256: PRK = HMAC(salt, ikm); OKM = HMAC(PRK, info||1)
//   zpc_hkdf_info(portal20, key_index32, eph_x32, sender20, out104)
//   zpc_decode_compressed_public_key(a, n) -> 1 / 0
//       decode_compressed_public_key(..).is_some(): n == 33, a[0] in {2, 3},
//       a[1..33] the x of a curve point
//   zpc_deposit_payload(portal, key_index, eph_x, sender, ss_x, nonce12,
//       ct, ct_len, tag16, out_to20, out_memo32) -> 1 / 0
//       inbox::recover_encrypted_payload after its Chaum-Pedersen check and
//       AES gas charge: key = hkdf(ss_x, "ecies-aes-key", info), AES-256-GCM
//       decrypt with empty AAD; 1 (Some) only when the tag is valid and the
//       plaintext is 64 bytes, then to = pt[0..20], memo = pt[20..52].
//   zpc_privacy_check_caller(caller20, accounts, n) -> 1 (Continue) when
//       caller equals one of the n packed 20-byte accounts, else 0 (Revert)
//   zpc_unauthorized_revert(out) -> 4: out[0..4] = Unauthorized() selector,
//       the revert data of privacy::check_caller

const ZPC_ENCRYPTED_PAYLOAD_PLAINTEXT_SIZE = 64;
const ZPC_AUTH_WD_PLAINTEXT_SIZE = 52;
const ZPC_COMPRESSED_PUBLIC_KEY_SIZE = 33;
const ZPC_AUTH_WD_ENCRYPTED_SIZE = 113;

var zpv_salt_aes: [u8; 16] = "ecies-aes-key";
var zpv_prk: [u8; 32];
var zpv_info: [u8; 104];
var zpv_key: [u8; 32];
var zpv_pt: [u8; 64];

fn zpc_hmac_sha256(key: u64, klen: u64, msg: u64, n: u64, out32: u64) -> u64 {
    return hm_sha256(key, klen, msg, n, out32);
}

fn zpc_hkdf_sha256(ikm: u64, salt: u64, salt_n: u64, info: u64, info_n: u64, out32: u64) -> u64 {
    hk_extract(salt, salt_n, ikm, 32, bufaddr(zpv_prk));
    hk_expand(bufaddr(zpv_prk), 32, info, info_n, 32, out32);
    return 0;
}

fn zpv_copy(dst: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        store8(dst + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn zpc_hkdf_info(portal: u64, key_index: u64, eph_x: u64, sender: u64, out104: u64) -> u64 {
    zpv_copy(out104, portal, 20);
    zpv_copy(out104 + 20, key_index, 32);
    zpv_copy(out104 + 52, eph_x, 32);
    zpv_copy(out104 + 84, sender, 20);
    return 0;
}

fn zpc_decode_compressed_public_key(a: u64, n: u64) -> u64 {
    if n != ZPC_COMPRESSED_PUBLIC_KEY_SIZE {
        return 0;
    }
    let p = load8(a);
    if p != 2 && p != 3 {
        return 0;
    }
    return zpv_recover_slots(a + 1, p, 0, 1);
}

fn zpc_deposit_payload(portal: u64, key_index: u64, eph_x: u64, sender: u64, ss_x: u64, nonce: u64, ct: u64, ct_len: u64, tag: u64, out_to: u64, out_memo: u64) -> u64 {
    // A ciphertext of any other length yields Ok(None) whether or not its
    // tag verifies, so it is not decrypted at all.
    if ct_len != ZPC_ENCRYPTED_PAYLOAD_PLAINTEXT_SIZE {
        return 0;
    }
    zpc_hkdf_info(portal, key_index, eph_x, sender, bufaddr(zpv_info));
    zpc_hkdf_sha256(ss_x, bufaddr(zpv_salt_aes), 13, bufaddr(zpv_info), 104, bufaddr(zpv_key));
    if zpc_aes_gcm_decrypt(bufaddr(zpv_key), nonce, ct, ct_len, 0, 0, tag, bufaddr(zpv_pt)) == 0 {
        return 0;
    }
    zpv_copy(out_to, bufaddr(zpv_pt), 20);
    zpv_copy(out_memo, bufaddr(zpv_pt) + 20, 32);
    return 1;
}

fn zpc_privacy_check_caller(caller: u64, accounts: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 4294967296 {
        let a = accounts + 20 * i;
        let same = 1;
        let j = 0;
        while j < 20 fuel 20 {
            if load8(a + j) != load8(caller + j) {
                same = 0;
            }
            j = j + 1;
        }
        if same == 1 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn zpc_unauthorized_revert(out4: u64) -> u64 {
    store8(out4, 0x82);
    store8(out4 + 1, 0xb4);
    store8(out4 + 2, 0x29);
    store8(out4 + 3, 0x00);
    return 4;
}
@legacy;
