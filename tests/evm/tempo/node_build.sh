#!/usr/bin/env bash
# Compile check of src-tl/exec/node_adapter.tl in a node build: node codec +
# node/iface.tl + its pc/state stubs (iface_exec_stub.tl replaced by the
# adapter) + the tl-exec lists without tempo_iface_stub.tl. Runs
# exec_block_begin on a T7 env. NODE=dir of a lane/node checkout (src-tl/node).
set -euo pipefail
TLC=${TLC:-$HOME/pyramid-workspace/wt/tl-exec/target/release/tlc}
N=${NODE:-$HOME/pyramid-workspace/wt/node}/src-tl/node
S=src-tl; C=$S/crypto; out=$(mktemp -d)
grep -q '^fn tempo_account_call' $N/*.tl || echo 'fn tempo_account_call(a: u64, i: u64, n: u64, g: u64, e: u64) -> u64 { return IF_UNAVAILABLE; }' > $out/acct.tl
touch $out/acct.tl
# state_destroy / state_has_storage (agreed with node2 / tl-store2 for
# node_adapter's write-back): stand-ins until node/iface_state_stub.tl has them.
grep -q '^fn state_destroy' $N/*.tl || echo 'fn state_destroy(a: u64) -> u64 { return IF_UNAVAILABLE; }' >> $out/acct.tl
grep -q '^fn state_has_storage' $N/*.tl || echo 'fn state_has_storage(a: u64) -> u64 { return 0; }' >> $out/acct.tl
grep -q '^fn state_exists' $N/*.tl || echo 'fn state_exists(a: u64) -> u64 { return 0; }' >> $out/acct.tl
# Fee manager hooks (node handler.tl) when the node checkout predates them.
grep -q '^fn tempo_tx_pre' $N/iface*.tl $N/handler.tl || echo 'fn tempo_tx_pre(s: u64, g: u64) -> u64 { return 0; } fn tempo_tx_post(s: u64, u: u64, g: u64) -> u64 { return 0; }' >> $out/acct.tl
echo 'fn main() -> u64 { tempo_schemas(); na_init(); let e = arena_alloc(200); store64(e + 64, 11); if exec_block_begin(e) != IF_OK { return 1; } return exec_block_end(e); }' > $out/main.tl
# src-tl/rlp.tl goes too: the node build brings node/rlp.tl (same names).
EX=$(tests/evm/files.sh | grep -v 'tempo_iface_stub\|src-tl/rt.tl\|lib/json.tl\|statetest.tl\|exec/root.tl\|src-tl/store/\|crypto/keccak\|crypto/sha256.tl\|crypto/secp256k1.tl\|crypto/ecrecover.tl\|crypto/hooks.tl\|src-tl/rlp.tl')
P256STUB=$N/crypto_stub_p256.tl; echo "$EX" | grep -q crypto/p256.tl && P256STUB=$C/webauthn.tl
"$TLC" build0 $S/rt.tl $N/hex.tl $C/keccak.tl $C/keccak_f.tl $C/sha256.tl $C/secp256k1.tl $C/ecrecover.tl $C/hooks.tl $P256STUB $S/rlp.tl $S/lib/mem.tl $N/rlp.tl $N/codec.tl $N/tempo.tl $N/sig.tl $N/sighash.tl $N/iface.tl $N/iface_pc_stub.tl $N/iface_state_stub.tl $EX $S/exec/node_adapter.tl $N/authhash.tl $N/handler.tl $out/acct.tl $out/main.tl -o $out/na >/dev/null
"$out/na" && echo 'node_adapter: node build ok'
