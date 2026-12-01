
def rep(p, old, new, cnt=1):
    s=open(p).read()
    assert s.count(old)>=1, (p, old)
    s=s.replace(old,new,cnt)
    open(p,'w').write(s)
rep('src-tl/xe/xe_nst_d3.tl', "fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {", "@total fn xn_ring_dump_has() -> u64 {\n    return 1;\n}\n\nfn xn_ring_dump_req(i0: u64, n: u64) -> u64 {")
rep('src-tl/xe/xe_nst.tl', "@total fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {", "@total fn xn_ring_dump_has() -> u64 {\n    return 0;\n}\n\n@total fn xn_ring_dump_req(i0: u64, n: u64) -> u64 {")
rep('src-tl/xe/xe_x4.tl', "    if xe_x4 == 1 && (x3_hln >= XE_RN || (tcx_x4() == 2 && x4_loaded == 1)) {",
    "    if (xe_x4 == 1 || x3r_cov_on() == 1) && (x3_hln >= XE_RN || (tcx_x4() == 2 && x4_loaded == 1)) {")
rep('src-tl/xe/xe_x3.tl', """        x4_ring_load();              // TL_XE=4: the whole ring once (xe_x4.tl), a one-time cost
        lus = x4_l_lus;
    }
""", """        x4_ring_load();              // TL_XE=4: the whole ring once (xe_x4.tl), a one-time cost
        lus = x4_l_lus;
    }
    if nc > 0 {
        x3r_step();                  // TL_X3_COV=1: the ring loaded off L's reads (xe_x3r.tl), a one-time cost
        lus = wadd(lus, x3r_l_us);
    }
""")
rep('src-tl/xe/xe_x3.tl', """        return x4_ring_skip(nc);     // TL_XE=4: the ring and seen table exact in the arenas (xe_x4.tl)
    }
""", """        return x4_ring_skip(nc);     // TL_XE=4: the ring and seen table exact in the arenas (xe_x4.tl)
    }
    x3r_need_reads();                // TL_X3_STRICT=1: a covered epoch reads nothing here (xe_x3r.tl)
""")
rep('src-tl/xe/xe_x3.tl', "    x4_print(0);\n", "    x4_print(0);\n    x3r_print(0);\n")
rep('src-tl/xe/xe_x3.tl', "    x4_print(1);\n", "    x4_print(1);\n    x3r_print(1);\n")
rep('src-tl/xe/xe.files', "xe/xe_x4.tl\n", "xe/xe_x4.tl\n# TL_X3_COV=1: x3's ring and seen table loaded whole, over disk3 by its\n# feeder off L (docs/engine/xe_x3.md \"Coverage\")\nxe/xe_x3r.tl\n")
