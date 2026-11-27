// node pre_cls.tl: pre-classified mempool entries, so the builder's
// classification (node/propose.tl pr_classify) of the common 0x76 shape
// neither decodes nor hashes on the validator's serial thread. Names pc_.
//
// pr_classify builds a one-transaction block (pr_block), decodes it
// (vt_decode), encodes the transaction again for the canonical check
// (enc_tx_2718 against the entry's bytes), recovers or looks up the sender,
// and for an expiring nonce hashes the signing payload twice (tx_sighash,
// then keccak(payload || sender): the replay hash). The split mempool
// process has done all of it already when admission took the tip20 fast
// shape (node/adm_fast.tl af_admit with a front worker's precompute,
// af_take): the worker re-encodes the transaction it decoded and compares
// it with its bytes (pc_canon) and keeps the replay hash (af_wfin), and
// af_admit fills a block (pc_mk) with what pr_classify sets for such an
// entry under the fork the mempool process admitted it at; the ready
// record carries it (node/val_rpc.tl spv_sink, at SPV_PC; node/spv.tl
// spv_take stores it per slot, pc_put) and pr_classify takes it (pc_take)
// when its fork is the one it classifies under, else classifies as before.
//
// The block (PC_SZ bytes): 0 the fork + 1 (0: none), 8 gas limit
// (imp_tx_gaslim), 16 max fee per gas (pr_tx_maxfee: saturated), 24
// is_payment under that fork (imp_is_payment), 32 valid_before, 40
// valid_after (each 0 when wider than 8 bytes, as pr_classify reads them),
// 48 the nonce, 64 the replay hash (pr_xh: keccak(signing payload ||
// sender), the fork T1B or later), 96 the max fee (pr_maxw: hd_spend of
// the gas limit and the max fee per gas word), 128 the fee token (20),
// 160 the sender (20), 192 the transaction hash.
// pc_mk writes one only for what pr_classify classifies this way on its
// own: a 0x76 transaction (a canonical encoding of the entry's bytes, so
// neither a system nor a subblock one: its nonce key is all ones) with a
// direct secp256k1 signature (no keychain: pr_kc PR_K_NONE), no fee payer
// (the sender pays), a 20-byte fee token (pr_fee_class: PR_F_FIXED), the
// nonce key 2^256 - 1 and a nonce of at most 8 bytes (pr_nchk PR_N_EXP),
// under T1B or later.
//
// This file is the producer's half (with node/adm_fast.tl, in every build
// that links the RPC pool, and drivers/node_build.tl's); node/pre_take.tl,
// linked after node/propose.tl, holds the slots' blocks and pc_take.
// TL_PRECLS (node/spv.tl spv_start; drivers/node_build.tl): 0 off
// (pc_take takes nothing), 1 on (the default in a validator), 2 the
// canary: a taken entry's gas limit one higher, which tests/node/build_bench
// must catch.

const PC_SZ = 224;
var pc_w: [u8; 32];

// 1 when decoded tx t encodes back (enc_tx_2718) to the n bytes at raw:
// pr_classify's canonical check.
@span(raw, n) fn pc_canon(t: u64, raw: u64, n: u64) -> u64 {
    if t >= POOL || n == 0 || n > ENC_CAP {
        return 0;
    }
    enc_init();
    enc_tx_2718(t);
    if wp != n {
        return 0;
    }
    return hd_eqs(enc_at(0, n), raw, n);
}

// Decoded tx t from from20 (recovered) under fork hf, its replay hash r32
// and its encoding canonical (pc_canon): its block at out (is_payment 0,
// filled by pc_pay; the hash by the caller), 1; 0 (the block's fork word
// 0) when pr_classify would classify it otherwise.
@span(from20, 20, r32, 32, out, PC_SZ) fn pc_mk(t: u64, from20: u64, hf: u64, r32: u64, out: u64) -> u64 {
    store64(out, 0);
    if t >= POOL || hf < Fork.T1B || hf >= 1000000 || TxType(pool_o(t)) != TxType.Tempo || dec_txl(t) != 0 || tx_direct_secp(t) == 0 {
        return 0;
    }
    let c = pool_v(t);
    let ft = fld(c, T_FEE_TOKEN);
    if pool_p(fld(c, T_FEE_PAYER)) != 0 || pool_p(ft) == 0 || pool_l(ft) != 20 {
        return 0;
    }
    let nk = fld(c, T_NONCE_KEY);
    if pool_l(nk) != 32 {
        return 0;
    }
    let np = pool_span(nk, 32);
    let i = 0;
    while i < 32 fuel 32 {
        if load8(np + i) != 255 {
            return 0;
        }
        i = i + 1;
    }
    let nf = fld(c, 7);
    if pool_l(nf) > 8 {
        return 0;
    }
    hd_zero(out, PC_SZ);
    let gl: Gas = pool_v(fld(c, 3));
    store64(out + 8, gl);
    let w: PriceW = bufaddr(pc_w);
    na_span(w, fld(c, 2));
    let mf = 18446744073709551615;
    if w_fits64(w) == 1 {
        mf = w_low64(w);
    }
    store64(out + 16, mf);
    let fb = fld(c, 8);
    let fa = fld(c, 9);
    if pool_l(fb) <= 8 {
        store64(out + 32, pool_v(fb));
    }
    if pool_l(fa) <= 8 {
        store64(out + 40, pool_v(fa));
    }
    store64(out + 48, pool_v(nf));
    hd_copy(out + 64, r32, 32);
    let mw: AmountW = out + 96;
    hd_spend(mw, gl, w);
    hd_copy(out + 128, pool_span(ft, 20), 20);
    hd_copy(out + 160, from20, 20);
    store64(out, hf + 1);
    return 1;
}

// Block b's is_payment := v (a block with no fork word stays empty).
@span(b, PC_SZ) fn pc_pay(b: u64, v: u64) -> u64 {
    if load64(b) != 0 {
        store64(b + 24, v);
    }
    return 0;
}

