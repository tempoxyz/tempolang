// zevm lane smoke driver: one block (advanceTempo + 2 legacy txs) over stub seams.
fn zt_cfg_put(p: u64, tag: u64, n: u64) -> u64 {
    store64(p, tag);
    store64(p + 8, n);
    return p + 16;
}
fn main() -> u64 {
    zt_init();
    zevm_init();
    // config: chain id, Paris at block 0, Shanghai/Cancun/Prague at ts 0, T13 at ts 0
    let c = arena_alloc(4096);
    let p = zt_cfg_put(c, 1, 8);
    store64(p, 421700001);
    p = p + 8;
    p = zt_cfg_put(p, 0x10e, 16);
    store64(p, 1); store64(p + 8, 0);
    p = p + 16;
    let f = 15;
    while f <= 18 fuel 4 {
        p = zt_cfg_put(p, 0x100 + f, 16);
        store64(p, 2); store64(p + 8, 0);
        p = p + 16;
        f = f + 1;
    }
    p = zt_cfg_put(p, 0x211, 16);
    store64(p, 2); store64(p + 8, 0);
    p = p + 16;
    spi_cfg = c;
    spi_cfg_len = p - c;
    // state: contract C = 0x00..c0 : PUSH1 2a PUSH1 00 SSTORE PUSH1 0 PUSH1 0 LOG0 STOP
    let ca = arena_alloc(32);
    store8(ca + 19, 0xc0);
    let code = arena_alloc(16);
    store8(code, 0x60); store8(code + 1, 0x2a); store8(code + 2, 0x60); store8(code + 3, 0);
    store8(code + 4, 0x55); store8(code + 5, 0x60); store8(code + 6, 0); store8(code + 7, 0x60);
    store8(code + 8, 0); store8(code + 9, 0xa0); store8(code + 10, 0);
    zt_add_account(ca, 1, code, 11);
    let sa = arena_alloc(32);
    store8(sa + 19, 0x5e);
    zt_add_account(sa, 0, code, 0);
    let tok = arena_alloc(32);
    store8(tok, 0x20); store8(tok + 1, 0xc0);
    zt_add_account(tok, 1, code, 1);
    zt_add_slot(tok, 0x5e, 1000000000000);
    // txs: id 0 and 1 from sender 0x..5e to C
    let k = 0;
    while k < 3 fuel 3 {
        let r = zt_txs + 128 * k;
        w_from_be(r, sa, 0, 20);
        w_from_be(r + 32, ca, 0, 20);
        store64(r + 64, 1000000);
        store64(r + 72, 2);
        store64(r + 80, k);
        if k == 2 {
            store64(r + 88, 0x76);
        }
        k = k + 1;
    }
    let txs = arena_alloc(64);
    let t0 = arena_alloc(8);
    store8(t0, 0);
    let t1 = arena_alloc(8);
    store8(t1, 1);
    store64(txs, t0); store64(txs + 8, 1);
    store64(txs + 16, t1); store64(txs + 24, 1);
    let t2 = arena_alloc(8);
    store8(t2, 2);
    store64(txs + 32, t2); store64(txs + 40, 1);
    // block
    let blk = arena_alloc(8 * 20);
    let ph = arena_alloc(32);
    let ben = arena_alloc(32);
    store8(ben + 19, 0xbe);
    let hdr = arena_alloc(64);
    let htbl = arena_alloc(16);
    store64(htbl, hdr); store64(htbl + 8, 40);
    let lst = arena_alloc(64);
    store8(lst + 31, 0x20);
    store64(blk + 8 * SPI_B_NUMBER, 5);
    store64(blk + 8 * SPI_B_PARENT_HASH, ph);
    store64(blk + 8 * SPI_B_TIMESTAMP, 1000);
    store64(blk + 8 * SPI_B_BENEFICIARY, ben);
    store64(blk + 8 * SPI_B_HEADERS, htbl);
    store64(blk + 8 * SPI_B_NHEADERS, 1);
    store64(blk + 8 * SPI_B_DEPOSITS, lst); store64(blk + 8 * SPI_B_DEPOSITS + 8, 64);
    store64(blk + 8 * SPI_B_DECRYPTIONS, lst); store64(blk + 8 * SPI_B_DECRYPTIONS + 8, 64);
    store64(blk + 8 * SPI_B_ENABLED_TOKENS, lst); store64(blk + 8 * SPI_B_ENABLED_TOKENS + 8, 64);
    store64(blk + 8 * SPI_B_NTXS, 3);
    store64(blk + 8 * SPI_B_TXS, txs);
    zt_blk = blk;
    let parent = arena_alloc(SH_SIZE);
    store64(parent + SH_GAS_LIMIT, 30000000);
    store64(parent + SH_FLAGS, SH_HAS_BASE_FEE);
    zevm_batch_begin();
    let r = zevm_execute_block(0, parent);
    put('r'); put(' '); put_num(r); put(' '); put_num(spf_err_code()); put(' '); put_num(zx_first); put(' '); put_num(zx_dberr); put(10);
    put('n'); put(' '); put_num(zevm_ntx()); put(' '); put_num(zevm_gas_used()); put(' '); put_num(zt_pc_calls); put(10);
    k = 0;
    while k < zevm_ntx() fuel 16 {
        put('t'); put(' '); put_num(zevm_rcpt_type(k)); put(' '); put_num(zevm_rcpt_success(k)); put(' '); put_num(zevm_rcpt_cumgas(k)); put(' '); zt_hex(zevm_rcpt_logs_addr(k), zevm_rcpt_logs_len(k)); put(' '); zt_hex(zevm_tx_addr(k), zevm_tx_len(k)); put(10);
        k = k + 1;
    }
    let root = arena_alloc(32);
    zst_state_root(root);
    flush();
    return 0;
}

@legacy;
