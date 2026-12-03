// Divergence D6 (lean/README.md): found by real-code fuzzing of
// src-tl/node/pc_lg_account_keychain.tl (tlg_account_keychain_nw / _pbuf).
// tl0c initializes data_size = 8 (src-tl/tl0c/parse.tl:916) to reserve the
// 8-byte depth word at ASM_DEPTH_ADDR = 0x10000000, so globals start at
// 0x10000008. Lean's layout (lean/Tl0/Semantics.lean) started at offset 0,
// placing bufaddr(b) 8 bytes too low. Fixed in Semantics.lean: both exit 8.
@legacy;
var b: [u8; 8];
fn main() -> u64 { return bufaddr(b) & 255; }
