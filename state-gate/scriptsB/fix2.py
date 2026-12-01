
import sys
def sub(path, pairs):
    s=open(path).read()
    for a,b,n in pairs:
        c=s.count(a)
        if c!=n: sys.exit(f"{path}: {a!r} count {c} != {n}")
        s=s.replace(a,b)
    open(path,'w').write(s)
P='src-tl/store/'
sub(P+'v2_file.tl',[
("@state(v2d_isopen, V2dFile.Closed)\n",'',1),
("""// The datadir file: closed, or open from v2d_open_fd (which v2d_open
// runs only while it is closed) until v2d_close or v2d_drop_fd.
machine V2dFile {
    Closed, Open;
    Closed -> Open;
""","""// The datadir file: closed, or open from v2d_open_fd until v2d_close or
// v2d_drop_fd. v2d_open runs v2d_open_fd only while it is closed, but from
// inside its path loop, whose calls store the place, so the open's store
// may see Open too (Open -> Open).
machine V2dFile {
    Closed, Open;
    Closed -> Open;
    Open -> Open;
""",1)])
sub(P+'v2_wal_file.tl',[
("@state(v2wd_isopen, V2wdFile.Closed)\n",'',1),
("""// The WAL file: closed, or open from v2wd_open_fd (which v2wd_open runs
// only while it is closed) until v2wd_close.
machine V2wdFile {
    Closed, Open;
    Closed -> Open;
""","""// The WAL file: closed, or open from v2wd_open_fd until v2wd_close.
// v2wd_open runs v2wd_open_fd only while it is closed, but from inside its
// path loop, whose calls store the place, so the open's store may see Open
// too (Open -> Open).
machine V2wdFile {
    Closed, Open;
    Closed -> Open;
    Open -> Open;
""",1)])

