// ndb_dump_none.tl: the NDB root engine's dump seams (store/ndb_r3.tl
// ndr_dserve) for builds without the Nonce precompile's tables (tests):
// every value gone, so a request is answered "not still".

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless ndb_dump_epoch "store/ndb.tl's own epoch counter; this stub answers 0";

@total @span(t, 96) fn ndb_dump_one(i: u64, e: u64, t: u64) -> u64 {
    return 2;
}

@total fn ndb_dump_epoch() -> u64 {
    return 0;
}

@total fn ndb_dump_ptr(e: u64) -> u64 {
    return 18446744073709551615;
}
