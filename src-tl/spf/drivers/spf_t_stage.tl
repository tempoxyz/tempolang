// spf drivers/spf_t_stage.tl: debug helper, reports which parsing stage rejects an SPFW
// file (spi_parse, scfg_parse, the ABI lists). Owner: driver+assembly lane.
fn main() -> u64 {
    read_all();
    let a = arena_alloc(len + 8);
    let i = 0;
    while i < len fuel MAX_SRC {
        store8(a + i, src[i]);
        i = i + 1;
    }
    put_num(spi_parse(a, len));
    put(' ');
    put_num(scfg_parse(spi_cfg, spi_cfg_len));
    put(' ');
    put_num(sp_check_abi_lists());
    put(' ');
    put_num(spi_nblocks);
    put('\n');
    flush();
    return 0;
}
@legacy;
