import os
os.chdir(os.path.expanduser('~/repos/tl-alloc'))
p='tests/store/canaries.sh'; s=open(p).read()
old_c="# mm_madv lets MADV_DONTNEED (4) through.)"
new_c="# lib/os.tl's os_madv lets MADV_DONTNEED (4) through.)"
old_m=r"""mutant prefault_frees_live mpt_mem.tl 's/mm_madv\(lo, hi - lo, 23\);\n    mm_popd = hi;/mm_madv(mm_pool, wsub(hi, mm_pool), 4);\n    mm_popd = hi;/; s/if adv != 10 && adv != 11 && adv != 23 \{/if adv != 4 && adv != 10 && adv != 11 && adv != 23 {/'"""
new_m=r"""mutant prefault_frees_live mpt_mem.tl 's/os_madv\(lo, hi - lo, 23\);\n    mm_popd = hi;/os_madv(mm_pool, wsub(hi, mm_pool), 4);\n    mm_popd = hi;/'"""
assert old_c in s and old_m in s
s=s.replace(old_c,new_c).replace(old_m,new_m)
open(p,'w').write(s)
