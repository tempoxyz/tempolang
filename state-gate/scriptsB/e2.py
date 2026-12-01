
import sys
def sub(path, pairs):
    s=open(path).read()
    for a,b,n in pairs:
        c=s.count(a)
        if c!=n: sys.exit(f"{path}: {a!r} count {c} != {n}")
        s=s.replace(a,b)
    open(path,'w').write(s)
P='src-tl/store/'
sub(P+'v2_eng.tl',[
("var v2e_bulk: u64;\n","""// The bulk genesis load: off, or loading from a create (eng_bulk_begin's
// v2_create) until eng_bulk_finish commits it as block 0.
machine V2eBulk {
    Off, Loading;
    Off -> Loading;
    Loading -> Off;
}
var v2e_bulk: V2eBulk;
""",1),
("    v2e_bulk = 1;\n","    v2e_bulk = V2eBulk.Loading;\n",1),
("    v2e_bulk = 0;\n","    v2e_bulk = V2eBulk.Off;\n",1),
("    if v2e_bulk == 1 {\n","    if v2e_bulk == V2eBulk.Loading {\n",1),
("    if v2e_bulk == 0 {\n","    if v2e_bulk == V2eBulk.Off {\n",5),
])
sub(P+'v2_file.tl',[
("var v2d_isopen: u64;\n","""// The datadir file: closed, or open from v2d_open_fd (which v2d_open
// runs only while it is closed) until v2d_close or v2d_drop_fd.
machine V2dFile {
    Closed, Open;
    Closed -> Open;
    Open -> Closed;
}
var v2d_isopen: V2dFile;
""",1),
("@total fn v2d_open_fd(create: u64)","@state(v2d_isopen, V2dFile.Closed)\n@total fn v2d_open_fd(create: u64)",1),
("    v2d_isopen = 1;\n","    v2d_isopen = V2dFile.Open;\n",1),
("        v2d_isopen = 0;\n","        v2d_isopen = V2dFile.Closed;\n",2),
("    if v2d_isopen == 1 {\n","    if v2d_isopen == V2dFile.Open {\n",3),
("    if v2d_isopen == 0 {\n","    if v2d_isopen == V2dFile.Closed {\n",1),
])
sub(P+'v2_sim.tl',[
("var v2d_isopen: u64;\n","""// The simulated device: closed, or open (store/v2_file.tl's V2dFile).
// Its open and close store unconditionally, so each state's edge to
// itself is declared.
machine V2dFile {
    Closed, Open;
    Closed -> Open | Closed;
    Open -> Closed | Open;
}
var v2d_isopen: V2dFile;
""",1),
("    v2d_isopen = 1;\n","    v2d_isopen = V2dFile.Open;\n",1),
("    v2d_isopen = 0;\n","    v2d_isopen = V2dFile.Closed;\n",1),
])
for f in ['v2_file_batch.tl','v2_sim_batch.tl']:
    sub(P+f,[("    if v2d_isopen == 0 {\n","    if v2d_isopen == V2dFile.Closed {\n",1)])
sub(P+'v2_wal_file.tl',[
("var v2wd_isopen: u64;\n","""// The WAL file: closed, or open from v2wd_open_fd (which v2wd_open runs
// only while it is closed) until v2wd_close.
machine V2wdFile {
    Closed, Open;
    Closed -> Open;
    Open -> Closed;
}
var v2wd_isopen: V2wdFile;
""",1),
("@total fn v2wd_open_fd(create: u64)","@state(v2wd_isopen, V2wdFile.Closed)\n@total fn v2wd_open_fd(create: u64)",1),
("    v2wd_isopen = 1;\n","    v2wd_isopen = V2wdFile.Open;\n",1),
("        v2wd_isopen = 0;\n","        v2wd_isopen = V2wdFile.Closed;\n",1),
("    if v2wd_isopen == 1 {\n","    if v2wd_isopen == V2wdFile.Open {\n",2),
("    if v2wd_isopen == 0 {\n","    if v2wd_isopen == V2wdFile.Closed {\n",3),
("    if v2wd_isopen == 0 || v2wd_sfly == 1 ||","    if v2wd_isopen == V2wdFile.Closed || v2wd_sfly == V2wdSync.Flying ||",1),
("var v2wd_sfly: u64;               // 1: a request is not answered yet\n","""// The syncer's request: none, or sent (v2wd_sync_send) and not answered
// yet (v2wd_sync_wait reads the answer).
machine V2wdSync {
    Idle, Flying;
    Idle -> Flying;
    Flying -> Idle;
}
var v2wd_sfly: V2wdSync;
""",1),
("    v2wd_sfly = 1;\n","    v2wd_sfly = V2wdSync.Flying;\n",1),
("    v2wd_sfly = 0;\n","    v2wd_sfly = V2wdSync.Idle;\n",1),
("    if v2wd_sfly == 0 {\n","    if v2wd_sfly == V2wdSync.Idle {\n",1),
])
sub(P+'v2_wal_sim.tl',[
("var v2wd_isopen: u64;\n","""// The simulated WAL region: closed, or open (store/v2_wal_file.tl's
// V2wdFile). Its open and close store unconditionally, so each state's
// edge to itself is declared.
machine V2wdFile {
    Closed, Open;
    Closed -> Open | Closed;
    Open -> Closed | Open;
}
var v2wd_isopen: V2wdFile;
""",1),
("    v2wd_isopen = 1;\n","    v2wd_isopen = V2wdFile.Open;\n",1),
("    v2wd_isopen = 0;\n","    v2wd_isopen = V2wdFile.Closed;\n",1),
("    if v2wd_isopen == 0 {\n","    if v2wd_isopen == V2wdFile.Closed {\n",1),
("var v2wd_sfly: u64;\n","""// A request sent and not waited for yet (store/v2_wal_file.tl's
// V2wdSync). A send stores Flying whatever it held, and the close Idle.
machine V2wdSync {
    Idle, Flying;
    Idle -> Flying | Idle;
    Flying -> Idle | Flying;
}
var v2wd_sfly: V2wdSync;
""",1),
("    v2wd_sfly = 1;\n","    v2wd_sfly = V2wdSync.Flying;\n",1),
("    v2wd_sfly = 0;\n","    v2wd_sfly = V2wdSync.Idle;\n",2),
("    if v2wd_sfly == 0 {\n","    if v2wd_sfly == V2wdSync.Idle {\n",1),
])
sub(P+'v2_merge.tl',[
("var v2g_selfcheck: u64;\n","""// The merges' self-check of the bucket records: a sample (the node's
// default, 0), every merge (1, every test driver) or none (2, tests of the
// install path). Drivers set it at their start.
machine V2gCheck {
    Sample, Every = 1, Install = 2;
    * -> Every;
    Every -> Install;
}
var v2g_selfcheck: V2gCheck;
""",1),
("    if v2g_selfcheck == 2 {\n","    if v2g_selfcheck == V2gCheck.Install {\n",1),
("if v2g_selfcheck != 2 && (v2g_selfcheck == 1 ||","if v2g_selfcheck != V2gCheck.Install && (v2g_selfcheck == V2gCheck.Every ||",1),
])
for f,n in [('drivers/v2_dst.tl',2),('drivers/v2g_dst.tl',1),('drivers/v3_pf_dst.tl',1),('drivers/v3_r3p_dst.tl',1)]:
    sub(P+f,[("    v2g_selfcheck = 1;\n","    v2g_selfcheck = V2gCheck.Every;\n",n)])
sub(P+'drivers/v2_dst.tl',[("        v2g_selfcheck = 2;\n","        v2g_selfcheck = V2gCheck.Install;\n",1)])

