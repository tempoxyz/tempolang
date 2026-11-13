// tl-exec precompiles: pc_call(n, buf, off, len, gas) for the precompile
// at address n. Returns 0 on success, 1 on failure (all forwarded gas is
// consumed, no output), 2 when not implemented here yet (the caller sets
// evm_unsupported). Sets pc_gas (gas used) and pc_out / pc_out_len.
// Implemented: 0x01 ecrecover and 0x06-0x08 bn254 (pc_bn.tl), 0x02 sha256,
// 0x03 ripemd160, 0x04 identity, 0x05 modexp (pc_modexp.tl), 0x09 blake2f.
// Still unsupported (status 2): 0x0a KZG, 0x0b-0x11 BLS12-381, 0x100 P256.

const PC_M32 = 4294967295;
const PC_OUT_CAP = 1048576;

var pc_gas: u64;
var pc_out: u64;
var pc_out_len: u64;
var pc_ready: u64;
var pc_fork: u64;
var pc_sha_k: [u64; 64];
var pc_sha_w: [u64; 64];
var pc_h: [u64; 8];
var pc_rl: [u64; 80];
var pc_rr: [u64; 80];
var pc_sl: [u64; 80];
var pc_sr: [u64; 80];
var pc_x: [u64; 16];
var pc_sigma: [u64; 160];
var pc_iv: [u64; 8];
var pc_v: [u64; 16];
var pc_m: [u64; 16];
var pc_blk: u64;

fn pc_init() -> u64 {
    if pc_ready == 1 {
        return 0;
    }
    pc_ready = 1;
    pc_out = arena_alloc(PC_OUT_CAP);
    pc_blk = arena_alloc(256);
    pc_memo_buf = arena_alloc(PC_MEMO_CAP + 8);
    pc_sha_k[0] = 1116352408;
    pc_sha_k[1] = 1899447441;
    pc_sha_k[2] = 3049323471;
    pc_sha_k[3] = 3921009573;
    pc_sha_k[4] = 961987163;
    pc_sha_k[5] = 1508970993;
    pc_sha_k[6] = 2453635748;
    pc_sha_k[7] = 2870763221;
    pc_sha_k[8] = 3624381080;
    pc_sha_k[9] = 310598401;
    pc_sha_k[10] = 607225278;
    pc_sha_k[11] = 1426881987;
    pc_sha_k[12] = 1925078388;
    pc_sha_k[13] = 2162078206;
    pc_sha_k[14] = 2614888103;
    pc_sha_k[15] = 3248222580;
    pc_sha_k[16] = 3835390401;
    pc_sha_k[17] = 4022224774;
    pc_sha_k[18] = 264347078;
    pc_sha_k[19] = 604807628;
    pc_sha_k[20] = 770255983;
    pc_sha_k[21] = 1249150122;
    pc_sha_k[22] = 1555081692;
    pc_sha_k[23] = 1996064986;
    pc_sha_k[24] = 2554220882;
    pc_sha_k[25] = 2821834349;
    pc_sha_k[26] = 2952996808;
    pc_sha_k[27] = 3210313671;
    pc_sha_k[28] = 3336571891;
    pc_sha_k[29] = 3584528711;
    pc_sha_k[30] = 113926993;
    pc_sha_k[31] = 338241895;
    pc_sha_k[32] = 666307205;
    pc_sha_k[33] = 773529912;
    pc_sha_k[34] = 1294757372;
    pc_sha_k[35] = 1396182291;
    pc_sha_k[36] = 1695183700;
    pc_sha_k[37] = 1986661051;
    pc_sha_k[38] = 2177026350;
    pc_sha_k[39] = 2456956037;
    pc_sha_k[40] = 2730485921;
    pc_sha_k[41] = 2820302411;
    pc_sha_k[42] = 3259730800;
    pc_sha_k[43] = 3345764771;
    pc_sha_k[44] = 3516065817;
    pc_sha_k[45] = 3600352804;
    pc_sha_k[46] = 4094571909;
    pc_sha_k[47] = 275423344;
    pc_sha_k[48] = 430227734;
    pc_sha_k[49] = 506948616;
    pc_sha_k[50] = 659060556;
    pc_sha_k[51] = 883997877;
    pc_sha_k[52] = 958139571;
    pc_sha_k[53] = 1322822218;
    pc_sha_k[54] = 1537002063;
    pc_sha_k[55] = 1747873779;
    pc_sha_k[56] = 1955562222;
    pc_sha_k[57] = 2024104815;
    pc_sha_k[58] = 2227730452;
    pc_sha_k[59] = 2361852424;
    pc_sha_k[60] = 2428436474;
    pc_sha_k[61] = 2756734187;
    pc_sha_k[62] = 3204031479;
    pc_sha_k[63] = 3329325298;
    pc_rl[0] = 0;
    pc_rl[1] = 1;
    pc_rl[2] = 2;
    pc_rl[3] = 3;
    pc_rl[4] = 4;
    pc_rl[5] = 5;
    pc_rl[6] = 6;
    pc_rl[7] = 7;
    pc_rl[8] = 8;
    pc_rl[9] = 9;
    pc_rl[10] = 10;
    pc_rl[11] = 11;
    pc_rl[12] = 12;
    pc_rl[13] = 13;
    pc_rl[14] = 14;
    pc_rl[15] = 15;
    pc_rl[16] = 7;
    pc_rl[17] = 4;
    pc_rl[18] = 13;
    pc_rl[19] = 1;
    pc_rl[20] = 10;
    pc_rl[21] = 6;
    pc_rl[22] = 15;
    pc_rl[23] = 3;
    pc_rl[24] = 12;
    pc_rl[25] = 0;
    pc_rl[26] = 9;
    pc_rl[27] = 5;
    pc_rl[28] = 2;
    pc_rl[29] = 14;
    pc_rl[30] = 11;
    pc_rl[31] = 8;
    pc_rl[32] = 3;
    pc_rl[33] = 10;
    pc_rl[34] = 14;
    pc_rl[35] = 4;
    pc_rl[36] = 9;
    pc_rl[37] = 15;
    pc_rl[38] = 8;
    pc_rl[39] = 1;
    pc_rl[40] = 2;
    pc_rl[41] = 7;
    pc_rl[42] = 0;
    pc_rl[43] = 6;
    pc_rl[44] = 13;
    pc_rl[45] = 11;
    pc_rl[46] = 5;
    pc_rl[47] = 12;
    pc_rl[48] = 1;
    pc_rl[49] = 9;
    pc_rl[50] = 11;
    pc_rl[51] = 10;
    pc_rl[52] = 0;
    pc_rl[53] = 8;
    pc_rl[54] = 12;
    pc_rl[55] = 4;
    pc_rl[56] = 13;
    pc_rl[57] = 3;
    pc_rl[58] = 7;
    pc_rl[59] = 15;
    pc_rl[60] = 14;
    pc_rl[61] = 5;
    pc_rl[62] = 6;
    pc_rl[63] = 2;
    pc_rl[64] = 4;
    pc_rl[65] = 0;
    pc_rl[66] = 5;
    pc_rl[67] = 9;
    pc_rl[68] = 7;
    pc_rl[69] = 12;
    pc_rl[70] = 2;
    pc_rl[71] = 10;
    pc_rl[72] = 14;
    pc_rl[73] = 1;
    pc_rl[74] = 3;
    pc_rl[75] = 8;
    pc_rl[76] = 11;
    pc_rl[77] = 6;
    pc_rl[78] = 15;
    pc_rl[79] = 13;
    pc_rr[0] = 5;
    pc_rr[1] = 14;
    pc_rr[2] = 7;
    pc_rr[3] = 0;
    pc_rr[4] = 9;
    pc_rr[5] = 2;
    pc_rr[6] = 11;
    pc_rr[7] = 4;
    pc_rr[8] = 13;
    pc_rr[9] = 6;
    pc_rr[10] = 15;
    pc_rr[11] = 8;
    pc_rr[12] = 1;
    pc_rr[13] = 10;
    pc_rr[14] = 3;
    pc_rr[15] = 12;
    pc_rr[16] = 6;
    pc_rr[17] = 11;
    pc_rr[18] = 3;
    pc_rr[19] = 7;
    pc_rr[20] = 0;
    pc_rr[21] = 13;
    pc_rr[22] = 5;
    pc_rr[23] = 10;
    pc_rr[24] = 14;
    pc_rr[25] = 15;
    pc_rr[26] = 8;
    pc_rr[27] = 12;
    pc_rr[28] = 4;
    pc_rr[29] = 9;
    pc_rr[30] = 1;
    pc_rr[31] = 2;
    pc_rr[32] = 15;
    pc_rr[33] = 5;
    pc_rr[34] = 1;
    pc_rr[35] = 3;
    pc_rr[36] = 7;
    pc_rr[37] = 14;
    pc_rr[38] = 6;
    pc_rr[39] = 9;
    pc_rr[40] = 11;
    pc_rr[41] = 8;
    pc_rr[42] = 12;
    pc_rr[43] = 2;
    pc_rr[44] = 10;
    pc_rr[45] = 0;
    pc_rr[46] = 4;
    pc_rr[47] = 13;
    pc_rr[48] = 8;
    pc_rr[49] = 6;
    pc_rr[50] = 4;
    pc_rr[51] = 1;
    pc_rr[52] = 3;
    pc_rr[53] = 11;
    pc_rr[54] = 15;
    pc_rr[55] = 0;
    pc_rr[56] = 5;
    pc_rr[57] = 12;
    pc_rr[58] = 2;
    pc_rr[59] = 13;
    pc_rr[60] = 9;
    pc_rr[61] = 7;
    pc_rr[62] = 10;
    pc_rr[63] = 14;
    pc_rr[64] = 12;
    pc_rr[65] = 15;
    pc_rr[66] = 10;
    pc_rr[67] = 4;
    pc_rr[68] = 1;
    pc_rr[69] = 5;
    pc_rr[70] = 8;
    pc_rr[71] = 7;
    pc_rr[72] = 6;
    pc_rr[73] = 2;
    pc_rr[74] = 13;
    pc_rr[75] = 14;
    pc_rr[76] = 0;
    pc_rr[77] = 3;
    pc_rr[78] = 9;
    pc_rr[79] = 11;
    pc_sl[0] = 11;
    pc_sl[1] = 14;
    pc_sl[2] = 15;
    pc_sl[3] = 12;
    pc_sl[4] = 5;
    pc_sl[5] = 8;
    pc_sl[6] = 7;
    pc_sl[7] = 9;
    pc_sl[8] = 11;
    pc_sl[9] = 13;
    pc_sl[10] = 14;
    pc_sl[11] = 15;
    pc_sl[12] = 6;
    pc_sl[13] = 7;
    pc_sl[14] = 9;
    pc_sl[15] = 8;
    pc_sl[16] = 7;
    pc_sl[17] = 6;
    pc_sl[18] = 8;
    pc_sl[19] = 13;
    pc_sl[20] = 11;
    pc_sl[21] = 9;
    pc_sl[22] = 7;
    pc_sl[23] = 15;
    pc_sl[24] = 7;
    pc_sl[25] = 12;
    pc_sl[26] = 15;
    pc_sl[27] = 9;
    pc_sl[28] = 11;
    pc_sl[29] = 7;
    pc_sl[30] = 13;
    pc_sl[31] = 12;
    pc_sl[32] = 11;
    pc_sl[33] = 13;
    pc_sl[34] = 6;
    pc_sl[35] = 7;
    pc_sl[36] = 14;
    pc_sl[37] = 9;
    pc_sl[38] = 13;
    pc_sl[39] = 15;
    pc_sl[40] = 14;
    pc_sl[41] = 8;
    pc_sl[42] = 13;
    pc_sl[43] = 6;
    pc_sl[44] = 5;
    pc_sl[45] = 12;
    pc_sl[46] = 7;
    pc_sl[47] = 5;
    pc_sl[48] = 11;
    pc_sl[49] = 12;
    pc_sl[50] = 14;
    pc_sl[51] = 15;
    pc_sl[52] = 14;
    pc_sl[53] = 15;
    pc_sl[54] = 9;
    pc_sl[55] = 8;
    pc_sl[56] = 9;
    pc_sl[57] = 14;
    pc_sl[58] = 5;
    pc_sl[59] = 6;
    pc_sl[60] = 8;
    pc_sl[61] = 6;
    pc_sl[62] = 5;
    pc_sl[63] = 12;
    pc_sl[64] = 9;
    pc_sl[65] = 15;
    pc_sl[66] = 5;
    pc_sl[67] = 11;
    pc_sl[68] = 6;
    pc_sl[69] = 8;
    pc_sl[70] = 13;
    pc_sl[71] = 12;
    pc_sl[72] = 5;
    pc_sl[73] = 12;
    pc_sl[74] = 13;
    pc_sl[75] = 14;
    pc_sl[76] = 11;
    pc_sl[77] = 8;
    pc_sl[78] = 5;
    pc_sl[79] = 6;
    pc_sr[0] = 8;
    pc_sr[1] = 9;
    pc_sr[2] = 9;
    pc_sr[3] = 11;
    pc_sr[4] = 13;
    pc_sr[5] = 15;
    pc_sr[6] = 15;
    pc_sr[7] = 5;
    pc_sr[8] = 7;
    pc_sr[9] = 7;
    pc_sr[10] = 8;
    pc_sr[11] = 11;
    pc_sr[12] = 14;
    pc_sr[13] = 14;
    pc_sr[14] = 12;
    pc_sr[15] = 6;
    pc_sr[16] = 9;
    pc_sr[17] = 13;
    pc_sr[18] = 15;
    pc_sr[19] = 7;
    pc_sr[20] = 12;
    pc_sr[21] = 8;
    pc_sr[22] = 9;
    pc_sr[23] = 11;
    pc_sr[24] = 7;
    pc_sr[25] = 7;
    pc_sr[26] = 12;
    pc_sr[27] = 7;
    pc_sr[28] = 6;
    pc_sr[29] = 15;
    pc_sr[30] = 13;
    pc_sr[31] = 11;
    pc_sr[32] = 9;
    pc_sr[33] = 7;
    pc_sr[34] = 15;
    pc_sr[35] = 11;
    pc_sr[36] = 8;
    pc_sr[37] = 6;
    pc_sr[38] = 6;
    pc_sr[39] = 14;
    pc_sr[40] = 12;
    pc_sr[41] = 13;
    pc_sr[42] = 5;
    pc_sr[43] = 14;
    pc_sr[44] = 13;
    pc_sr[45] = 13;
    pc_sr[46] = 7;
    pc_sr[47] = 5;
    pc_sr[48] = 15;
    pc_sr[49] = 5;
    pc_sr[50] = 8;
    pc_sr[51] = 11;
    pc_sr[52] = 14;
    pc_sr[53] = 14;
    pc_sr[54] = 6;
    pc_sr[55] = 14;
    pc_sr[56] = 6;
    pc_sr[57] = 9;
    pc_sr[58] = 12;
    pc_sr[59] = 9;
    pc_sr[60] = 12;
    pc_sr[61] = 5;
    pc_sr[62] = 15;
    pc_sr[63] = 8;
    pc_sr[64] = 8;
    pc_sr[65] = 5;
    pc_sr[66] = 12;
    pc_sr[67] = 9;
    pc_sr[68] = 12;
    pc_sr[69] = 5;
    pc_sr[70] = 14;
    pc_sr[71] = 6;
    pc_sr[72] = 8;
    pc_sr[73] = 13;
    pc_sr[74] = 6;
    pc_sr[75] = 5;
    pc_sr[76] = 15;
    pc_sr[77] = 13;
    pc_sr[78] = 11;
    pc_sr[79] = 11;
    pc_sigma[0] = 0;
    pc_sigma[1] = 1;
    pc_sigma[2] = 2;
    pc_sigma[3] = 3;
    pc_sigma[4] = 4;
    pc_sigma[5] = 5;
    pc_sigma[6] = 6;
    pc_sigma[7] = 7;
    pc_sigma[8] = 8;
    pc_sigma[9] = 9;
    pc_sigma[10] = 10;
    pc_sigma[11] = 11;
    pc_sigma[12] = 12;
    pc_sigma[13] = 13;
    pc_sigma[14] = 14;
    pc_sigma[15] = 15;
    pc_sigma[16] = 14;
    pc_sigma[17] = 10;
    pc_sigma[18] = 4;
    pc_sigma[19] = 8;
    pc_sigma[20] = 9;
    pc_sigma[21] = 15;
    pc_sigma[22] = 13;
    pc_sigma[23] = 6;
    pc_sigma[24] = 1;
    pc_sigma[25] = 12;
    pc_sigma[26] = 0;
    pc_sigma[27] = 2;
    pc_sigma[28] = 11;
    pc_sigma[29] = 7;
    pc_sigma[30] = 5;
    pc_sigma[31] = 3;
    pc_sigma[32] = 11;
    pc_sigma[33] = 8;
    pc_sigma[34] = 12;
    pc_sigma[35] = 0;
    pc_sigma[36] = 5;
    pc_sigma[37] = 2;
    pc_sigma[38] = 15;
    pc_sigma[39] = 13;
    pc_sigma[40] = 10;
    pc_sigma[41] = 14;
    pc_sigma[42] = 3;
    pc_sigma[43] = 6;
    pc_sigma[44] = 7;
    pc_sigma[45] = 1;
    pc_sigma[46] = 9;
    pc_sigma[47] = 4;
    pc_sigma[48] = 7;
    pc_sigma[49] = 9;
    pc_sigma[50] = 3;
    pc_sigma[51] = 1;
    pc_sigma[52] = 13;
    pc_sigma[53] = 12;
    pc_sigma[54] = 11;
    pc_sigma[55] = 14;
    pc_sigma[56] = 2;
    pc_sigma[57] = 6;
    pc_sigma[58] = 5;
    pc_sigma[59] = 10;
    pc_sigma[60] = 4;
    pc_sigma[61] = 0;
    pc_sigma[62] = 15;
    pc_sigma[63] = 8;
    pc_sigma[64] = 9;
    pc_sigma[65] = 0;
    pc_sigma[66] = 5;
    pc_sigma[67] = 7;
    pc_sigma[68] = 2;
    pc_sigma[69] = 4;
    pc_sigma[70] = 10;
    pc_sigma[71] = 15;
    pc_sigma[72] = 14;
    pc_sigma[73] = 1;
    pc_sigma[74] = 11;
    pc_sigma[75] = 12;
    pc_sigma[76] = 6;
    pc_sigma[77] = 8;
    pc_sigma[78] = 3;
    pc_sigma[79] = 13;
    pc_sigma[80] = 2;
    pc_sigma[81] = 12;
    pc_sigma[82] = 6;
    pc_sigma[83] = 10;
    pc_sigma[84] = 0;
    pc_sigma[85] = 11;
    pc_sigma[86] = 8;
    pc_sigma[87] = 3;
    pc_sigma[88] = 4;
    pc_sigma[89] = 13;
    pc_sigma[90] = 7;
    pc_sigma[91] = 5;
    pc_sigma[92] = 15;
    pc_sigma[93] = 14;
    pc_sigma[94] = 1;
    pc_sigma[95] = 9;
    pc_sigma[96] = 12;
    pc_sigma[97] = 5;
    pc_sigma[98] = 1;
    pc_sigma[99] = 15;
    pc_sigma[100] = 14;
    pc_sigma[101] = 13;
    pc_sigma[102] = 4;
    pc_sigma[103] = 10;
    pc_sigma[104] = 0;
    pc_sigma[105] = 7;
    pc_sigma[106] = 6;
    pc_sigma[107] = 3;
    pc_sigma[108] = 9;
    pc_sigma[109] = 2;
    pc_sigma[110] = 8;
    pc_sigma[111] = 11;
    pc_sigma[112] = 13;
    pc_sigma[113] = 11;
    pc_sigma[114] = 7;
    pc_sigma[115] = 14;
    pc_sigma[116] = 12;
    pc_sigma[117] = 1;
    pc_sigma[118] = 3;
    pc_sigma[119] = 9;
    pc_sigma[120] = 5;
    pc_sigma[121] = 0;
    pc_sigma[122] = 15;
    pc_sigma[123] = 4;
    pc_sigma[124] = 8;
    pc_sigma[125] = 6;
    pc_sigma[126] = 2;
    pc_sigma[127] = 10;
    pc_sigma[128] = 6;
    pc_sigma[129] = 15;
    pc_sigma[130] = 14;
    pc_sigma[131] = 9;
    pc_sigma[132] = 11;
    pc_sigma[133] = 3;
    pc_sigma[134] = 0;
    pc_sigma[135] = 8;
    pc_sigma[136] = 12;
    pc_sigma[137] = 2;
    pc_sigma[138] = 13;
    pc_sigma[139] = 7;
    pc_sigma[140] = 1;
    pc_sigma[141] = 4;
    pc_sigma[142] = 10;
    pc_sigma[143] = 5;
    pc_sigma[144] = 10;
    pc_sigma[145] = 2;
    pc_sigma[146] = 8;
    pc_sigma[147] = 4;
    pc_sigma[148] = 7;
    pc_sigma[149] = 6;
    pc_sigma[150] = 1;
    pc_sigma[151] = 5;
    pc_sigma[152] = 15;
    pc_sigma[153] = 11;
    pc_sigma[154] = 9;
    pc_sigma[155] = 14;
    pc_sigma[156] = 3;
    pc_sigma[157] = 12;
    pc_sigma[158] = 13;
    pc_sigma[159] = 0;
    pc_iv[0] = 7640891576956012808;
    pc_iv[1] = 13503953896175478587;
    pc_iv[2] = 4354685564936845355;
    pc_iv[3] = 11912009170470909681;
    pc_iv[4] = 5840696475078001361;
    pc_iv[5] = 11170449401992604703;
    pc_iv[6] = 2270897969802886507;
    pc_iv[7] = 6620516959819538809;
    return 0;
}

// Highest precompile address of the fork.
// Also records the fork for pc_call (callers ask pc_count(fork) before
// calling a precompile).
fn pc_count(fork: u64) -> u64 {
    pc_fork = fork;
    if fork >= FORK_PRAGUE {
        return 17;
    }
    return 10;
}

// 1 if address n (low word of an address with zero upper words) is a
// precompile in the fork: 1..pc_count(fork), plus 0x100 P256VERIFY from Osaka.
fn pc_is_precompile(n: u64, fork: u64) -> u64 {
    let c = pc_count(fork);
    if n >= 1 && n <= c {
        return 1;
    }
    return n == 256 && fork >= FORK_OSAKA;
}

fn pc_words(n: u64) -> u64 {
    return (n + 31) / 32;
}

// The byte i of the input, zero past its end.
fn pc_in(buf: u64, off: u64, len: u64, i: u64) -> u64 {
    if i < len {
        return load8(buf + off + i);
    }
    return 0;
}

fn pc_rotr32(x: u64, n: u64) -> u64 {
    return ((x >> n) | (x << (32 - n))) & PC_M32;
}

fn pc_rotl32(x: u64, n: u64) -> u64 {
    return ((x << n) | (x >> (32 - n))) & PC_M32;
}

// --- sha256 ---

fn sha_block(b: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        pc_sha_w[i] = (load8(b + 4 * i) << 24) | (load8(b + 4 * i + 1) << 16) | (load8(b + 4 * i + 2) << 8) | load8(b + 4 * i + 3);
        i = i + 1;
    }
    while i < 64 fuel 48 {
        let w15 = pc_sha_w[i - 15];
        let w2 = pc_sha_w[i - 2];
        let s0 = (((w15 >> 7) | (w15 << 25)) & PC_M32) ^ (((w15 >> 18) | (w15 << 14)) & PC_M32) ^ (w15 >> 3);
        let s1 = (((w2 >> 17) | (w2 << 15)) & PC_M32) ^ (((w2 >> 19) | (w2 << 13)) & PC_M32) ^ (w2 >> 10);
        pc_sha_w[i] = (pc_sha_w[i - 16] + s0 + pc_sha_w[i - 7] + s1) & PC_M32;
        i = i + 1;
    }
    let a = pc_h[0];
    let bb = pc_h[1];
    let c = pc_h[2];
    let d = pc_h[3];
    let e = pc_h[4];
    let f = pc_h[5];
    let g = pc_h[6];
    let h = pc_h[7];
    i = 0;
    while i < 64 fuel 64 {
        let s1 = (((e >> 6) | (e << 26)) & PC_M32) ^ (((e >> 11) | (e << 21)) & PC_M32) ^ (((e >> 25) | (e << 7)) & PC_M32);
        let ch = (e & f) ^ ((e ^ PC_M32) & g);
        let t1 = (h + s1 + ch + pc_sha_k[i] + pc_sha_w[i]) & PC_M32;
        let s0 = (((a >> 2) | (a << 30)) & PC_M32) ^ (((a >> 13) | (a << 19)) & PC_M32) ^ (((a >> 22) | (a << 10)) & PC_M32);
        let mj = (a & bb) ^ (a & c) ^ (bb & c);
        let t2 = (s0 + mj) & PC_M32;
        h = g;
        g = f;
        f = e;
        e = (d + t1) & PC_M32;
        d = c;
        c = bb;
        bb = a;
        a = (t1 + t2) & PC_M32;
        i = i + 1;
    }
    pc_h[0] = (pc_h[0] + a) & PC_M32;
    pc_h[1] = (pc_h[1] + bb) & PC_M32;
    pc_h[2] = (pc_h[2] + c) & PC_M32;
    pc_h[3] = (pc_h[3] + d) & PC_M32;
    pc_h[4] = (pc_h[4] + e) & PC_M32;
    pc_h[5] = (pc_h[5] + f) & PC_M32;
    pc_h[6] = (pc_h[6] + g) & PC_M32;
    pc_h[7] = (pc_h[7] + h) & PC_M32;
    return 0;
}

// Fills the 64-byte block k of the padded message (big-endian bit length).
fn pc_pad_block(buf: u64, off: u64, len: u64, k: u64, big_endian: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        let p = k * 64 + i;
        let v = 0;
        if p < len {
            v = load8(buf + off + p);
        } else if p == len {
            v = 0x80;
        }
        store8(pc_blk + i, v);
        i = i + 1;
    }
    return 0;
}

fn pc_put_len(k: u64, len: u64, nblocks: u64, big_endian: u64) -> u64 {
    if k + 1 == nblocks {
        let bits = len * 8;
        let i = 0;
        while i < 8 fuel 8 {
            let byte = (bits >> (8 * i)) & 255;
            if big_endian == 1 {
                store8(pc_blk + 63 - i, byte);
            } else {
                store8(pc_blk + 56 + i, byte);
            }
            i = i + 1;
        }
    }
    return 0;
}

fn pc_sha256(buf: u64, off: u64, len: u64, out: u64) -> u64 {
    pc_h[0] = 1779033703;
    pc_h[1] = 3144134277;
    pc_h[2] = 1013904242;
    pc_h[3] = 2773480762;
    pc_h[4] = 1359893119;
    pc_h[5] = 2600822924;
    pc_h[6] = 528734635;
    pc_h[7] = 1541459225;
    let nblocks = (len + 9 + 63) / 64;
    let nf = len / 64;
    pc_sha_blocks(buf + off, nf);
    let k = nf;
    while k < nblocks fuel 2 {
        pc_pad_block(buf, off, len, k, 1);
        pc_put_len(k, len, nblocks, 1);
        pc_sha_blocks(pc_blk, 1);
        k = k + 1;
    }
    let i = 0;
    while i < 8 fuel 8 {
        store8(out + 4 * i, pc_h[i] >> 24);
        store8(out + 4 * i + 1, (pc_h[i] >> 16) & 255);
        store8(out + 4 * i + 2, (pc_h[i] >> 8) & 255);
        store8(out + 4 * i + 3, pc_h[i] & 255);
        i = i + 1;
    }
    return 0;
}

// --- ripemd160 ---

fn rmd_f(j: u64, x: u64, y: u64, z: u64) -> u64 {
    if j < 16 {
        return x ^ y ^ z;
    }
    if j < 32 {
        return (x & y) | ((x ^ PC_M32) & z);
    }
    if j < 48 {
        return (x | (y ^ PC_M32)) ^ z;
    }
    if j < 64 {
        return (x & z) | (y & (z ^ PC_M32));
    }
    return x ^ (y | (z ^ PC_M32));
}

fn rmd_kl(j: u64) -> u64 {
    if j < 16 {
        return 0;
    }
    if j < 32 {
        return 1518500249;
    }
    if j < 48 {
        return 1859775393;
    }
    if j < 64 {
        return 2400959708;
    }
    return 2840853838;
}

fn rmd_kr(j: u64) -> u64 {
    if j < 16 {
        return 1352829926;
    }
    if j < 32 {
        return 1548603684;
    }
    if j < 48 {
        return 1836072691;
    }
    if j < 64 {
        return 2053994217;
    }
    return 0;
}

fn rmd_block(b: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        pc_x[i] = load8(b + 4 * i) | (load8(b + 4 * i + 1) << 8) | (load8(b + 4 * i + 2) << 16) | (load8(b + 4 * i + 3) << 24);
        i = i + 1;
    }
    let al = pc_h[0];
    let bl = pc_h[1];
    let cl = pc_h[2];
    let dl = pc_h[3];
    let el = pc_h[4];
    let ar = al;
    let br = bl;
    let cr = cl;
    let dr = dl;
    let er = el;
    let j = 0;
    while j < 80 fuel 80 {
        let t = (pc_rotl32((al + rmd_f(j, bl, cl, dl) + pc_x[pc_rl[j]] + rmd_kl(j)) & PC_M32, pc_sl[j]) + el) & PC_M32;
        al = el;
        el = dl;
        dl = pc_rotl32(cl, 10);
        cl = bl;
        bl = t;
        t = (pc_rotl32((ar + rmd_f(79 - j, br, cr, dr) + pc_x[pc_rr[j]] + rmd_kr(j)) & PC_M32, pc_sr[j]) + er) & PC_M32;
        ar = er;
        er = dr;
        dr = pc_rotl32(cr, 10);
        cr = br;
        br = t;
        j = j + 1;
    }
    let t = (pc_h[1] + cl + dr) & PC_M32;
    pc_h[1] = (pc_h[2] + dl + er) & PC_M32;
    pc_h[2] = (pc_h[3] + el + ar) & PC_M32;
    pc_h[3] = (pc_h[4] + al + br) & PC_M32;
    pc_h[4] = (pc_h[0] + bl + cr) & PC_M32;
    pc_h[0] = t;
    return 0;
}

// The 20-byte digest, left-padded to 32 bytes at out.
fn pc_ripemd160(buf: u64, off: u64, len: u64, out: u64) -> u64 {
    pc_h[0] = 0x67452301;
    pc_h[1] = 0xefcdab89;
    pc_h[2] = 0x98badcfe;
    pc_h[3] = 0x10325476;
    pc_h[4] = 0xc3d2e1f0;
    let nblocks = (len + 9 + 63) / 64;
    let k = 0;
    while k < nblocks fuel 1073741824 {
        pc_pad_block(buf, off, len, k, 0);
        pc_put_len(k, len, nblocks, 0);
        rmd_block(pc_blk);
        k = k + 1;
    }
    let i = 0;
    while i < 12 fuel 12 {
        store8(out + i, 0);
        i = i + 1;
    }
    i = 0;
    while i < 5 fuel 5 {
        store8(out + 12 + 4 * i, pc_h[i] & 255);
        store8(out + 12 + 4 * i + 1, (pc_h[i] >> 8) & 255);
        store8(out + 12 + 4 * i + 2, (pc_h[i] >> 16) & 255);
        store8(out + 12 + 4 * i + 3, pc_h[i] >> 24);
        i = i + 1;
    }
    return 0;
}

// --- blake2f (EIP-152) ---

fn pc_rotr64(x: u64, n: u64) -> u64 {
    return (x >> n) | (x << (64 - n));
}

fn b2_g(a: u64, b: u64, c: u64, d: u64, x: u64, y: u64) -> u64 {
    pc_v[a] = wadd(wadd(pc_v[a], pc_v[b]), x);
    pc_v[d] = pc_rotr64(pc_v[d] ^ pc_v[a], 32);
    pc_v[c] = wadd(pc_v[c], pc_v[d]);
    pc_v[b] = pc_rotr64(pc_v[b] ^ pc_v[c], 24);
    pc_v[a] = wadd(wadd(pc_v[a], pc_v[b]), y);
    pc_v[d] = pc_rotr64(pc_v[d] ^ pc_v[a], 16);
    pc_v[c] = wadd(pc_v[c], pc_v[d]);
    pc_v[b] = pc_rotr64(pc_v[b] ^ pc_v[c], 63);
    return 0;
}

fn pc_le64(p: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = v | (load8(p + i) << (8 * i));
        i = i + 1;
    }
    return v;
}

fn pc_blake2f(buf: u64, off: u64, len: u64, gas: u64) -> u64 {
    if len != 213 {
        return 1;
    }
    let p = buf + off;
    let rounds = (load8(p) << 24) | (load8(p + 1) << 16) | (load8(p + 2) << 8) | load8(p + 3);
    let f = load8(p + 212);
    if f > 1 {
        return 1;
    }
    if rounds > gas {
        return 1;
    }
    pc_gas = rounds;
    let i = 0;
    while i < 8 fuel 8 {
        pc_h[i] = pc_le64(p + 4 + 8 * i);
        i = i + 1;
    }
    i = 0;
    while i < 16 fuel 16 {
        pc_m[i] = pc_le64(p + 68 + 8 * i);
        i = i + 1;
    }
    let t0 = pc_le64(p + 196);
    let t1 = pc_le64(p + 204);
    i = 0;
    while i < 8 fuel 8 {
        pc_v[i] = pc_h[i];
        pc_v[i + 8] = pc_iv[i];
        i = i + 1;
    }
    pc_v[12] = pc_v[12] ^ t0;
    pc_v[13] = pc_v[13] ^ t1;
    if f == 1 {
        pc_v[14] = pc_v[14] ^ 18446744073709551615;
    }
    pc_b2_rounds_fast(rounds);
    i = 0;
    while i < 8 fuel 8 {
        let h = pc_h[i] ^ pc_v[i] ^ pc_v[i + 8];
        let k = 0;
        while k < 8 fuel 8 {
            store8(pc_out + 8 * i + k, (h >> (8 * k)) & 255);
            k = k + 1;
        }
        i = i + 1;
    }
    pc_out_len = 64;
    return 0;
}

// --- one-entry memo for the hash precompiles (pure functions; a contract
// hashing the same buffer in a loop pays the hash once) ---

const PC_MEMO_CAP = 1048576;
var pc_memo_buf: u64;
var pc_memo_n: u64;
var pc_memo_len: u64;
var pc_memo_out: [u64; 4];

// 1 and pc_out = the cached digest when (n, input) matches the last hash.
fn pc_memo_hit(n: u64, p: u64, len: u64) -> u64 {
    if pc_memo_n != n || pc_memo_len != len || pc_memo_buf == 0 {
        return 0;
    }
    let i = 0;
    while i + 8 <= len fuel PC_MEMO_CAP {
        if load64(p + i) != load64(pc_memo_buf + i) {
            return 0;
        }
        i = i + 8;
    }
    while i < len fuel 8 {
        if load8(p + i) != load8(pc_memo_buf + i) {
            return 0;
        }
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        store64(pc_out + 8 * i, pc_memo_out[i]);
        i = i + 1;
    }
    return 1;
}

fn pc_memo_put(n: u64, p: u64, len: u64) -> u64 {
    if len > PC_MEMO_CAP {
        pc_memo_n = 0;
        return 0;
    }
    let i = 0;
    while i + 8 <= len fuel PC_MEMO_CAP {
        store64(pc_memo_buf + i, load64(p + i));
        i = i + 8;
    }
    while i < len fuel 8 {
        store8(pc_memo_buf + i, load8(p + i));
        i = i + 1;
    }
    i = 0;
    while i < 4 fuel 4 {
        pc_memo_out[i] = load64(pc_out + 8 * i);
        i = i + 1;
    }
    pc_memo_n = n;
    pc_memo_len = len;
    return 0;
}

// --- dispatch ---

fn pc_call(n: u64, buf: u64, off: u64, len: u64, gas: u64) -> u64 {
    pc_gas = 0;
    pc_out_len = 0;
    if n == 2 || n == 3 || n == 4 {
        let base = 15;
        let per = 3;
        if n == 2 {
            base = 60;
            per = 12;
        } else if n == 3 {
            base = 600;
            per = 120;
        }
        let cost = base + per * pc_words(len);
        if cost > gas {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        if n == 4 {
            if len > PC_OUT_CAP {
                return 2;
            }
            let i = 0;
            while i < len fuel PC_OUT_CAP {
                store8(pc_out + i, load8(buf + off + i));
                i = i + 1;
            }
            pc_out_len = len;
        } else if pc_memo_hit(n, buf + off, len) == 1 {
            pc_out_len = 32;
        } else {
            if n == 2 {
                pc_sha256(buf, off, len, pc_out);
            } else {
                pc_ripemd160(buf, off, len, pc_out);
            }
            pc_out_len = 32;
            pc_memo_put(n, buf + off, len);
        }
        return 0;
    }
    if n == 1 || n == 6 || n == 7 || n == 8 {
        let cost = 3000;
        if n == 6 {
            cost = 150;
        } else if n == 7 {
            cost = 6000;
        } else if n == 8 {
            cost = 45000 + 34000 * (len / 192);
        }
        if cost > gas || len > 192 * 100000 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        let st = 0;
        if n == 1 {
            st = pc_ecrecover(buf, off, len);
        } else if n == 6 {
            st = pc_bn_add(buf, off, len);
        } else if n == 7 {
            st = pc_bn_mul(buf, off, len);
        } else {
            if len % 192 != 0 {
                st = 1;
            } else {
                st = pc_bn_pairing(buf, off, len);
            }
        }
        if st != 0 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n == 5 {
        let st = pc_modexp(buf, off, len, gas);
        if st == 1 {
            pc_out_len = 0;
        }
        return st;
    }
    if n == 10 {
        if gas < 50000 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = 50000;
        let st = pc_kzg(buf, off, len);
        if st != 0 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n >= 11 && n <= 17 {
        let cost = pc_bls_gas(n, len);
        if cost > gas {
            pc_gas = gas;
            return 1;
        }
        pc_gas = cost;
        let st = pc_bls(n, buf, off, len);
        if st == 1 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    if n == 256 {
        if gas < 6900 {
            pc_gas = gas;
            return 1;
        }
        pc_gas = 6900;
        return pc_p256(buf, off, len);
    }
    if n == 9 {
        let st = pc_blake2f(buf, off, len, gas);
        if st != 0 {
            pc_gas = gas;
            pc_out_len = 0;
        }
        return st;
    }
    return 2;
}
