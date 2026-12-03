// r3x_none.tl: store/r3.tl's external-owner seam (r3_config_xown mode
// Ext, docs/engine/ndb.md (b)) in every build without an external store
// of that owner's storage. Such a build never configures Ext, so r3 never
// calls these: a call is a wiring error, and each answers 1, which r3
// turns into R3Err.Ext (r3_xfail: the close fails, r3_root answers it), so
// no root is ever made without the owner's storage.
//   r3x_put(slot32, val32)  a write of the owner's storage (hashed slot,
//                           32-byte big-endian value; zero deletes): 0 ok
//   r3x_wipe()              the owner's storage emptied: 0 ok
//   r3x_close(bn)           block bn closed at this position: 0 ok
//   r3x_root(bn, out32)     the owner's storage root after block bn, once
//                           the store has it (waits): 0 ok
//   r3x_dead()              1 when the store is gone (the producer asks while
//                           it waits on its workers); 0 here

@deterministic;

// units (docs/ARCHITECTURE.md, "Domain units by default")
unitless r3x_close "bn: store/r3.tl's close number as its seam passes it, a plain count";
unitless r3x_root "bn: store/r3.tl's close number as its seam passes it, a plain count";

@total @span(slot32, 32, val32, 32) fn r3x_put(slot32: u64, val32: u64) -> u64 {
    return 1;
}

@total fn r3x_wipe() -> u64 {
    return 1;
}

@total fn r3x_dead() -> u64 {
    return 0;
}

@total fn r3x_close(bn: u64) -> u64 {
    return 1;
}

@total @span(out32, 32) fn r3x_root(bn: u64, out32: u64) -> u64 {
    return 1;
}

// An XRANGE (r3_xrange): only disk3's seam publishes one, so here it is a
// wiring error, r3's R3Err.Ext rather than a root without its writes.
@total fn r3x_range(off: u64, n: u64) -> u64 {
    return r3_xfail(10);
}
unitless r3x_range.off "a ring index of the seam's write ring as r3 carries it (an XRANGE record's word), not an offset r3 adds to";
