// The secret-handling entry points of src-tl/crypto: ctlint (run on
// src-tl/crypto/*.tl followed by this file) fails unless each is a ct_ or a
// "// ct-entry" function, so whatever touches a key, a nonce or a plaintext
// stays inside the constant-time checks, callees included.
//
// Ed25519 signing and key expansion (commonware-stream's handshake, node keys)
// ct-require: ed25519_sign ed25519_sign_ns ed25519_pubkey
// X25519 (the transport's ephemeral key agreement)
// ct-require: x25519 x25519_base
// secp256k1 recoverable ECDSA signing
// ct-require: sign_hash
// ChaCha20-Poly1305 (the transport's AEAD)
// ct-require: cp_seal cp_open cp_aead_begin cp_seal_part cp_open_part cp_seal_end cp_open_end
// HMAC-SHA256 and HKDF (the transport's key schedule)
// ct-require: hm_sha256 hk_extract hk_expand
// secp256k1 ECDH (devp2p's ECIES under the validator's enode key)
// ct-require: ecdh_mul
