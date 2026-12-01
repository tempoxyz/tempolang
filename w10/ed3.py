
import re,os
os.chdir(os.path.expanduser('~/repos/tl-os2'))
def sub(path, pat, rep, n=1, flags=re.S):
    s=open(path).read(); s2,k=re.subn(pat,rep,s,flags=flags)
    if k!=n: print("FAIL",path,pat[:60],k); return
    open(path,'w').write(s2)
def rep(path, old, new, n=1):
    s=open(path).read(); k=s.count(old)
    if k!=n: print("FAIL",path,old[:60],k); return
    open(path,'w').write(s.replace(old,new))
# remove shm defs
sub('src-tl/store/v2_delta.tl', r'\n// The index.s regions ask for huge pages, as v3t_shm.s do:.*?fn v2l_shm\(n: u64\) -> u64 \{\n.*?\n\}\n', '\n')
rep('src-tl/store/v2_delta.tl','world v2_delta_os { spawn: v2l_shm, v2l_getpid, v2l_alive; disk: v2l_punch_raw; }','world v2_delta_os { spawn: v2l_getpid, v2l_alive; }')
sub('src-tl/store/v2_import.tl', r'@trusted\("raw syscall: mmap\(NULL, n[^\n]*fn v2i_shm\(n: u64\) -> u64 \{\n.*?\n\}\n\n', '')
rep('src-tl/store/v2_import.tl','world v2_import_os { spawn: v2i_shm, v2i_fork,','world v2_import_os { spawn: v2i_fork,')
sub('src-tl/store/v2_root.tl', r'@trusted\("raw syscall: mmap\(NULL, n[^\n]*fn v2r_shm\(n: u64\) -> u64 \{\n.*?\n\}\n\n', '')
rep('src-tl/store/v2_root.tl','world v2_root_os { spawn: v2r_shm, v2r_fork,','world v2_root_os { spawn: v2r_fork,')
sub('src-tl/store/v3_rt.tl', r'// Huge pages where the kernel gives them to shared memory\n.*?fn v3t_shm\(n: u64\) -> u64 \{\n.*?\n\}\n\n', '')
rep('src-tl/store/v3_rt.tl','world v3_rt_os { spawn: v3t_wof, v3t_shm; clock: v3t_rd_nap; }','world v3_rt_os { spawn: v3t_wof; clock: v3t_rd_nap; }')
# inline forwarders
rep('src-tl/node/state_disk3_stx.tl','    return r3s_populate(p, n);\n','    os_madv(p, n, 23);\n    return 0;\n')
rep('src-tl/store/drivers/r3_bench.tl','r3s_populate(wsb, 40 * B_WSCAP);','os_madv(wsb, 40 * B_WSCAP, 23);')
rep('src-tl/store/drivers/r3_bench.tl','r3s_populate(ktb, ktn);','os_madv(ktb, ktn, 23);')
rep('src-tl/store/r3.tl','r3s_populate(mpt_sl(r3_pool(), R3_PB, (nx << 7), 33554432), 33554432);','os_madv(mpt_sl(r3_pool(), R3_PB, (nx << 7), 33554432), 33554432, 23);')
rep('src-tl/store/r3.tl','    r3s_huge(r3_pool(), R3_PB);','    os_madv(r3_pool(), R3_PB, 14);')
rep('src-tl/xe/xe_nb.tl','xo_dontneed(rp, rn);','os_madv(rp, rn, 4);')
rep('src-tl/xe/xe_nb.tl','xo_dontneed(ep, en);','os_madv(ep, en, 4);')
rep('src-tl/xe/xe_x4.tl','xo_dontneed(imp_kept_m(), IMP_KEPT_REC);','os_madv(imp_kept_m(), IMP_KEPT_REC, 4);')
rep('src-tl/xe/xe_x4.tl','xo_dontneed(imp_kept_logs_m(), IMP_KEPT_CAP);','os_madv(imp_kept_logs_m(), IMP_KEPT_CAP, 4);')
# nd_ -> os_
for f in ['src-tl/node/pr_bp.tl','src-tl/node/propose.tl','src-tl/node/spv.tl']:
    s=open(f).read()
    s=s.replace('nd_region(','os_region(').replace('nd_prefault(','os_prefault(').replace('node/hex.tl nd_region','lib/os.tl os_region').replace('node/hex.tl nd_prefault','lib/os.tl os_prefault')
    open(f,'w').write(s)
for f in ['src-tl/exec/par_ahead.tl','src-tl/node/import.tl','src-tl/node/state_disk3_hot.tl','src-tl/node/state_disk3_rd.tl','src-tl/node/vpx.tl']:
    s=open(f).read()
    s=s.replace('the nd_shm map','the os_map(n, 1) map').replace('nd_shm-byte','os_map-byte').replace('-byte nd_shm map','-byte os_map(n, 1) map').replace('mapping nd_shm made','mapping os_map(n, 1) made').replace("spv_start's nd_shm mappings","spv_start's os_map(n, 1) mappings").replace('maps with nd_shm','maps with os_map(n, 1)')
    open(f,'w').write(s)
rep('src-tl/store/r3.tl','shared mapping r3s_shm made in r3_start','shared mapping os_shm made in r3_start')
