// Aligned carve-outs of a global array (tl0c/region.tl rg_align, rg_gnz):
// "(bufaddr(b) + (A - 1)) & ~(A - 1)", A a power of two, is at or above
// b's base with size(b) - (A - 1) bytes left, so it may be stored into a
// "@span(K) var g: u64;" with K <= size(b) - (A - 1); a store that proves
// its K bytes by its region leaves g known nonzero for the rest of the
// walk, so the stores right after it (at constant offsets and in a loop)
// are proven. The mask on the left, a smaller alignment than the slack
// and a 16-byte alignment are proven too.
// Runs: exit 0.
const K = 880;
@span(K) var g_st: u64;
@span(64) var g_ctl: u64;
@span(32) var g_sm: u64;
var g_stb: [u8; 960];
var g_ctlb: [u8; 127];
var g_smb: [u8; 48];

fn st_init() -> u64 {
    if g_st == 0 {
        g_st = (bufaddr(g_stb) + 63) & 18446744073709551552;
        let i = 0;
        while i < 24 fuel 24 {
            store64(g_st + 400 + 8 * i, i);
            i = i + 1;
        }
        store8(g_st + K - 1, 1);
    }
    return 0;
}

fn ctl_init() -> u64 {
    // ~63 on the left; a 64-byte alignment of a 127-byte array keeps 64
    g_ctl = 18446744073709551552 & (bufaddr(g_ctlb) + 63);
    store64(g_ctl + 56, 7);
    return 0;
}

fn sm_init() -> u64 {
    // + 15 & ~15: 16-byte aligned, 48 - 15 = 33 bytes; then a 4-byte
    // alignment of an offset of 15 (at most 3 off): still 33 bytes
    g_sm = (bufaddr(g_smb) + 15) & 18446744073709551600;
    store8(g_sm + 31, 2);
    g_sm = (bufaddr(g_smb) + 15) & 18446744073709551612;
    store8(g_sm + 31, 3);
    return 0;
}

fn main() -> u64 {
    st_init();
    ctl_init();
    sm_init();
    if g_st == 0 { return 1; }
    if g_ctl == 0 { return 1; }
    if g_sm == 0 { return 1; }
    if (g_st & 63) != 0 || (g_ctl & 63) != 0 || (g_sm & 3) != 0 { return 2; }
    let v = load64(g_st + 400 + 8 * 23) ^ load8(g_st + K - 1) ^ load64(g_ctl + 56) ^ load8(g_sm + 31);
    return v ^ 18;
}
