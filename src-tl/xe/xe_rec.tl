// xe_rec.tl: xe's decoded transaction record (XR), docs/engine/xe_intake.md
// section 2.1. A front worker decodes, hashes and recovers each transaction
// once into one 256-byte record (four cache lines); admission, the leader,
// the kernel and the sealer read it and never decode or hash the
// transaction again. Line 0 holds everything the kernel's hot loop reads,
// so a transaction costs it one line plus the seen slot's for the nonce
// insert. Fields are little-endian; u32 and u16 fields share words, read
// and written whole (a record has one writer at a time: its front worker
// until it is published, then admission).
//
// line 0   0  u32 sender_idx | 4 u32 recip_idx (account indexes, XR_NOIDX unresolved)
//          8  u16 token_col | 10 u16 fee_col (balance columns, XR_NOCOL: general tier)
//         12  u32 flags: bits 0-3 XR_F_*, bits 4-7 the hot kind (XR_K_*), bits 8-15 the
//             refusal code, bits 16-27 the calldata's offset in the raw bytes (the
//             memo of transferWithMemo is the 32 bytes at raw + offset + 68)
//         16  u64 gas_limit | 24 u64 valid_before | 32 u64 max_fee_per_gas
//         40  u64 max_priority_fee_per_gas | 48 u128 amount
// line 1  64  u64 pos (the producer's ring position) | 72 u32 raw_len | 76 u32 intrinsic gas
//         80  u64 raw_ref (the raw EIP-2718 bytes' offset in the producer's raw arena)
//         88  u64 valid_after | 96 tx hash (32)
// line 2 128  replay hash (32) | 160 seen slot (32)
// line 3 192  sender (20) | 212 recipient (20) | 232 token (20)
//        252  u32 seen_kid: the seen key's id in xe's key table (src-tl/xe/xe_st.tl),
//             written by the leader once it interned the key, before the kernel runs

// Static budgets (@insns): each accessor's bound with its address sum's
// overflow trap kept, the case of a build where some caller does not prove
// the record's span (tl0c compiles the sum without its trap only when every
// call proves it), so one budget holds in every build that links this file.

const XR_SZ = 256;
const XR_IDX = 0;            // u32 sender_idx, u32 recip_idx
const XR_COLF = 8;           // u16 token_col, u16 fee_col, u32 flags
const XR_GAS = 16;
const XR_VB = 24;
const XR_MAXFEE = 32;
const XR_PRIO = 40;
const XR_AMT = 48;           // low 64 bits; the high 64 at 56
const XR_POS = 64;
const XR_LEN = 72;           // u32 raw_len, u32 intrinsic gas
const XR_RAW = 80;
const XR_VA = 88;
const XR_HASH = 96;
const XR_REPLAY = 128;
const XR_SEEN = 160;
const XR_SENDER = 192;
const XR_TO = 212;
const XR_TOKEN = 232;
const XR_SEEN_KID = 252;     // u32

const XR_F_HOT = 1;          // the hot shape (af_shape's and hd_ft_admit's)
const XR_F_SENDER = 2;       // the sender was recovered
const XR_F_ADMIT = 4;        // admitted
const XR_K_SHIFT = 4;        // flags bits 4-7: which hot call
const XR_K_TRANSFER = 1;     // transfer(to, amount): 0xa9059cbb, 68 bytes of calldata
const XR_K_MEMO = 2;         // transferWithMemo(to, amount, memo): 0x95777d59, 100 bytes
const XR_CD_SHIFT = 16;      // flags bits 16-27: the calldata's offset in the raw bytes
const XR_NOIDX = 4294967295;
const XR_NOCOL = 65535;

@insns(15)
@total @span(r, XR_SZ) fn xr_sender_idx(r: u64) -> u64 {
    return load64(r + XR_IDX) & 4294967295;
}

@insns(15)
@total @span(r, XR_SZ) fn xr_recip_idx(r: u64) -> u64 {
    return load64(r + XR_IDX) >> 32;
}

@insns(27)
@total @span(r, XR_SZ) fn xr_set_idx(r: u64, sender_idx: u64, recip_idx: u64) -> u64 {
    store64(r + XR_IDX, (sender_idx & 4294967295) | ((recip_idx & 4294967295) << 32));
    return 0;
}

@insns(16)
@total @span(r, XR_SZ) fn xr_token_col(r: u64) -> u64 {
    return load64(r + XR_COLF) & 65535;
}

@insns(17)
@total @span(r, XR_SZ) fn xr_fee_col(r: u64) -> u64 {
    return (load64(r + XR_COLF) >> 16) & 65535;
}

@insns(16)
@total @span(r, XR_SZ) fn xr_flags(r: u64) -> u64 {
    return load64(r + XR_COLF) >> 32;
}

@insns(33)
@total @span(r, XR_SZ) fn xr_set_colf(r: u64, token_col: u64, fee_col: u64, flags: u64) -> u64 {
    store64(r + XR_COLF, (token_col & 65535) | ((fee_col & 65535) << 16) | ((flags & 4294967295) << 32));
    return 0;
}

@insns(16)
@total @span(r, XR_SZ) fn xr_raw_len(r: u64) -> u64 {
    return load64(r + XR_LEN) & 4294967295;
}

@insns(16)
@total @span(r, XR_SZ) fn xr_igas(r: u64) -> u64 {
    return load64(r + XR_LEN) >> 32;
}

@insns(28)
@total @span(r, XR_SZ) fn xr_set_len(r: u64, raw_len: u64, igas: u64) -> u64 {
    store64(r + XR_LEN, (raw_len & 4294967295) | ((igas & 4294967295) << 32));
    return 0;
}
