
import re,sys
def sub(path, pairs):
    s=open(path).read()
    for a,b,n in pairs:
        c=s.count(a)
        if c!=n: sys.exit(f"{path}: {a!r} count {c} != {n}")
        s=s.replace(a,b)
    open(path,'w').write(s)
P='src-tl/store/'
sub(P+'v2.tl',[
("var v2_rd_idx: u64;\n","""// Which reader this is: a full one (the zero state), an index-only one
// (v2_rd_index_only, set unconditionally at its setup) or a lean index-only
// one (v2_rd_lean_on, only from Index).
machine V2Reader {
    Full, Index = 1, Lean = 2;
    * -> Index;
    Index -> Lean;
}
var v2_rd_idx: V2Reader;
""",1),
("    v2_rd_idx = 1;\n","    v2_rd_idx = V2Reader.Index;\n",1),
("    if v2_rd_idx == 1 {\n        v2_rd_idx = 2;","    if v2_rd_idx == V2Reader.Index {\n        v2_rd_idx = V2Reader.Lean;",1),
("    if v2_rd_idx == 2 {\n        lean = 1;","    if v2_rd_idx == V2Reader.Lean {\n        lean = 1;",1),
("rc == 0 && v2_rd_idx != 0 {","rc == 0 && v2_rd_idx != V2Reader.Full {",1),
("var v2sx_in: u64;                // 1: v2x_dir and v2x_cb are a bank's\n","""// Whose index v2x_dir and v2x_cb are: this process's own buffers, or a
// bank's (v2sx_install; v2sx_own gives the own ones back).
machine V2sxIdx {
    Own, Bank;
    Own -> Bank;
    Bank -> Bank | Own;
}
var v2sx_in: V2sxIdx;
""",1),
("    if v2sx_in == 1 && v2sx_pdir","    if v2sx_in == V2sxIdx.Bank && v2sx_pdir",1),
("        v2sx_in = 0;\n","        v2sx_in = V2sxIdx.Own;\n",1),
("    v2sx_in = 1;\n","    v2sx_in = V2sxIdx.Bank;\n",1),
("    v2sx_nobank = 1;\n    return v2sx_in;\n","    v2sx_nobank = V2sxBanks.Refuse;\n    if v2sx_in == V2sxIdx.Bank {\n        return 1;\n    }\n    return 0;\n",1),
("@total fn v2sx_inbank() -> u64 {\n    return v2sx_in;\n","@total fn v2sx_inbank() -> u64 {\n    if v2sx_in == V2sxIdx.Bank {\n        return 1;\n    }\n    return 0;\n",1),
("var v2sx_nobank: u64;            // 1: this reader installs no bank (v2sx_refuse)\n","""// Whether this reader installs the owner's banks, or refuses them from
// v2sx_refuse on (which may run again on a reader that already refused).
machine V2sxBanks {
    Take, Refuse;
    Take -> Refuse;
    Refuse -> Refuse;
}
var v2sx_nobank: V2sxBanks;
""",1),
("    if v2sx_nobank == 1 && v2sx_canary","    if v2sx_nobank == V2sxBanks.Refuse && v2sx_canary",1),
])
sub(P+'v2_delta.tl',[
("var v2l_veiled: u64;              // 1: the top layer is hidden (v2l_veil)\n","""// The top layer: shown, or hidden (v2l_veil) until v2l_unveil; each
// halts when called in the other's state.
machine V2lTop {
    Shown, Veiled;
    Shown -> Veiled;
    Veiled -> Shown;
}
var v2l_veiled: V2lTop;
""",1),
("|| v2l_veiled == 1 {\n        return 0;","|| v2l_veiled == V2lTop.Veiled {\n        return 0;",1),
("    if v2l_veiled == 1 || v2l_n == 0","    if v2l_veiled == V2lTop.Veiled || v2l_n == 0",1),
("    v2l_veiled = 1;\n","    v2l_veiled = V2lTop.Veiled;\n",1),
("    if v2l_veiled == 0 || v2l_n >= V2L_LCAP","    if v2l_veiled == V2lTop.Shown || v2l_n >= V2L_LCAP",1),
("    v2l_veiled = 0;\n","    v2l_veiled = V2lTop.Shown;\n",1),
("v2l_rscan == 0 && v2l_veiled == 0 &&","v2l_rscan == 0 && v2l_veiled == V2lTop.Shown &&",1),
])

