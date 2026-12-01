import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p = 'src-tl/node/import.tl'
s = open(p).read()
i = s.index('@trusted("madvise(2) MADV_POPULATE_WRITE (23) of the whole pages over [a, a + len)')
j = s.index('\n}\n', i) + 3
s = s[:i] + s[j:].lstrip('\n')
s = s.replace('imp_px_pop(ipx_mem(), PX_HDR * n);', 'nd_prefault(ipx_mem(), PX_HDR * n, 0);')
s = s.replace('imp_px_pop(ipx_reg(w), est);', 'nd_prefault(ipx_reg(w), est, 0);')
s = s.replace('// (imp_px_rate). A kernel without the advice faults them as before.',
              '// (imp_px_rate), through node/hex.tl nd_prefault. A kernel without the\n// advice faults them as before.')
open(p, 'w').write(s)
p = 'src-tl/drivers/node_follow.tl'
s = open(p).read()
s = s.replace('    imp_px_pop(pax_lgm, YF_LPOP);                      //', '    nd_prefault(pax_lgm, YF_LPOP, 0);                  //')
s = s.replace('    imp_px_pop(wadd(pax_lgm, PAX_LOGCAP), YF_LPOP);    //', '    nd_prefault(wadd(pax_lgm, PAX_LOGCAP), YF_LPOP, 0); //')
open(p, 'w').write(s)
