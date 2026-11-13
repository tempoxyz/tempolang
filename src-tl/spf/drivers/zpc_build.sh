#!/usr/bin/env bash
# zpc lane test build: exec lists + header/rlp + privacy crypto + zpc files + driver(s).
set -euo pipefail
cd "$(dirname "$0")/../../.."
ZPC="src-tl/spf/drivers/zpc_ztx_stub.tl src-tl/crypto/sha512.tl src-tl/crypto/ed25519.tl src-tl/spf/rlp.tl src-tl/spf/header.tl src-tl/crypto/hmac_sha256.tl src-tl/crypto/aes.tl src-tl/crypto/aes_gcm.tl src-tl/spf/zpc_aes_gcm.tl src-tl/spf/zpc_chaum_pedersen.tl src-tl/spf/zpc_ecies.tl src-tl/spf/zpc_core.tl src-tl/spf/zpc_tip403.tl src-tl/spf/zpc_keychain.tl src-tl/spf/zpc_tip20.tl src-tl/spf/zpc_l1.tl src-tl/spf/zpc_tstate.tl src-tl/spf/zpc_inbox.tl src-tl/spf/zpc_outbox.tl src-tl/spf/zpc_misc.tl src-tl/spf/zpc_main.tl"
out="$1"; shift
./target/release/tlc build0 $(tests/evm/files.sh) $ZPC "$@" -o "$out"

