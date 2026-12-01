import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='src-tl/lib/os.tl'; s=open(p).read()
a="exec's transient indexes and digest cache (node/handler.tl hd_fk_madv, before the worker rebuilds them), and the disk3 nonce tables and the stager's consumed ring pages (node/state_disk3_hot.tl, node/state_disk3_stx.tl)"
b="exec's transient indexes and digest cache (node/handler.tl hd_fk_madv, before the worker rebuilds them), xe's private scratch it drops (xe/xe_sys.tl xo_dontneed), the disk3 nonce tables and the stager's consumed ring pages (node/state_disk3_hot.tl, node/state_disk3_stx.tl) and the delta layer arena's freed ranges (store/v2_delta.tl)"
assert a in s; s=s.replace(a,b)
a="10/11 are passed only for whole mappings the caller owns (store/mpt_mem.tl's pool and tables, store/state_r3.tl's and drivers/node_follow.tl's mappings read from /proc/self/maps)"
b="10/11 are passed only for mappings the caller owns, so only what a later fork inherits changes (store/mpt_mem.tl's pool and tables, store/fork_skip.tl's and drivers/node_follow.tl's mappings read from /proc/self/maps, xe/xe_sys.tl xo_dontfork)"
assert a in s; s=s.replace(a,b)
open(p,'w').write(s)
