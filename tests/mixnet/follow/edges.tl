// Actual TL edge tests, not a Python reimplementation of the new kernels.
var mfe_data: [u8; 24];
var mfe_lfs: [u8; 4] = "\n\n\n";
var mfe_many: [u8; 65536];
var mfe_out: [u8; 65537];
var mfe_tokens: [u8; 12] = ", \ta,,b\nc";
var mfe_g: [u8; 2] = "G";
var mfe_tail: [u8; 11] = " gone\nG\nX\n";
var mfe_kept: [u8; 6] = "G\nX\n";
@total fn main() -> u64 {
    if mf_token_start(bufaddr(mfe_tokens), 9, 0) != 3 { return 1; }
    if mf_token_end(bufaddr(mfe_tokens), 9, 3) != 4 { return 2; }
    if mf_token_start(bufaddr(mfe_tokens), 9, 4) != 6 { return 3; }
    if mf_token_start(bufaddr(mfe_tokens), 9, 12) != 12 { return 4; }
    if mf_snapshot_next(bufaddr(mfe_data), 0) != U64_ALL { return 5; }
    if mf_snapshot_next(bufaddr(mfe_data), 23) != U64_ALL { return 6; }
    if mf_snapshot_next(bufaddr(mfe_data), 24) != 1 { return 7; }
    mfe_data[16] = 41;
    if mf_snapshot_next(bufaddr(mfe_data), 24) != 42 { return 8; }
    mfe_data[16] = 255; mfe_data[17] = 255; mfe_data[18] = 255;
    mfe_data[19] = 255; mfe_data[20] = 255; mfe_data[21] = 255;
    mfe_data[22] = 255; mfe_data[23] = 127;
    if mf_snapshot_next(bufaddr(mfe_data), 24) != U64_ALL { return 9; }
    mfe_data[16] = 254;
    if mf_snapshot_next(bufaddr(mfe_data), 24) != 9223372036854775807 { return 10; }
    mf_filter_state = 0;
    if mf_genesis_chunk(bufaddr(mfe_g), 1, bufaddr(mfe_out), 65537) != 0 { return 11; }
    if mf_filter_state != 1 { return 12; }
    if mf_genesis_chunk(bufaddr(mfe_tail), 10, bufaddr(mfe_out), 65537) != 4 { return 13; }
    if flb_eq(bufaddr(mfe_out), bufaddr(mfe_kept), 4) == 0 { return 14; }
    if mf_filter_state != 0 { return 15; }
    if mf_trim(bufaddr(mfe_kept), 4) != 3 { return 16; }
    if mf_after(9, 1) != 1 { return 17; }
    if mf_after(7, 0) != 2 { return 18; }
    if mf_after(0, 1) != 3 { return 19; }
    if mf_after(0, 0) != 4 { return 20; }
    if mf_trim(bufaddr(mfe_lfs), 0) != 0 { return 21; }
    if mf_trim(bufaddr(mfe_lfs), 3) != 0 { return 22; }
    if mf_trim(bufaddr(mfe_tokens), 9) != 9 { return 23; }
    if mf_trim(bufaddr(mfe_many), 65536) != 65536 { return 24; }
    return 0;
}
