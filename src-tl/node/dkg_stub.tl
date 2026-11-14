// Stand-in for node/dkg.tl when a build lacks its ed25519 / BLS12-381 files
// (stub exec): every T15 boundary check is unavailable (2), so import.tl
// reports the block unavailable rather than valid.
var dkg_reason: u64;
var dkg_ran: u64;

fn dkg_boundary_check(number: u64, epoch_len: u64, extra: u64, extra_len: u64) -> u64 {
    if epoch_len == 0 || (number + 1) % epoch_len != 0 {
        return 0;
    }
    return 2;
}
@legacy;
