// zpc test stubs (driver-only): tdb_read_storage until tempo_db.tl lands.
var zts_l1_val: u64;   // word returned for every L1 read (0 = zero)

fn tdb_read_storage(account20: u64, slot32: u64, block: u64, out32: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(out32 + i, 0);
        i = i + 1;
    }
    return 0;
}


// zevm.tl's zx_has_code (non-empty code hash) for standalone zpc tests.
fn zx_has_code(i: u64) -> u64 {
    return sx_clen[i] != 0;
}

var zx_soft: u64;
var zx_first: u64;     // zevm_iface.tl's block error flag (zpc_l1_read_unmetered)
@legacy;
