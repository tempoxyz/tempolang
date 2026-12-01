
p='src-tl/xe/xe_x3r.tl'
s=open(p).read()
old="""    let rn = x3_l_rfn;
    let ok = x3_ring_sync(p0, XE_RN);
    x3r_n_win = wadd(x3r_n_win, wsub(x3_l_rfn, rn));
    x3_l_rfn = rn;"""
new="""    let rn = x3_l_rfn;
    let ok = x3_ring_sync(p0, XE_RN);
    x3_l_rfn = rn;                   // its reads apart from x3_rfill_n, as x4_ring_load's"""
assert old in s; s=s.replace(old,new)
old="""    } else if dump == 0 {
        x3r_finish();                // in memory: the whole ring read here"""
new="""    } else if dump == 0 {
        x3r_mem();                   // in memory: the whole ring read here"""
assert old in s; s=s.replace(old,new)
open(p,'w').write(s)
p='tests/node/xe_x3/run.sh'
s=open(p).read()
anchor="""  cmp -s "$W/$inp.b" "$W/$inp.qb" && echo "xe_x3: $inp: TL_XE=4 arrival order: chain identical" || f "$inp: the TL_XE=4 arrival-order chain differs"
"""
add="""  # TL_X3_COV=1 (src-tl/xe/xe_x3r.tl): TL_XE=3 with the ring loaded whole
  # once an epoch, strict (TL_X3_STRICT=1: a fill read once covered halts);
  # the chain TL_XE=3's in both orders, and with no cache drop covered with
  # no fill read
  TL_XE=3 TL_X3_COV=1 TL_X3_STRICT=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.c3" 2> /dev/null || f "$inp: TL_X3_COV=1 chain run failed"
  grep '^[ASBR] ' "$W/$inp.c3" > "$W/$inp.c" || :
  cmp -s "$W/$inp.p" "$W/$inp.c" && echo "xe_x3: $inp: TL_X3_COV=1: chain identical to TL_XE=3's" || f "$inp: the TL_X3_COV=1 chain differs from TL_XE=3's: $(cmp "$W/$inp.p" "$W/$inp.c" 2>&1 | head -1)"
  c3r=$(grep '^RESULT blocks=' "$W/$inp.c3" | head -1)
  if [ "$decoy" = 0 ]; then
    [ "$(kv x3r_cov "$c3r")" = 1 ] && [ "$(kv x3_rfill_n "$c3r")" = 0 ] && echo "xe_x3: $inp: TL_X3_COV=1: ring covered (x3r_us=$(kv x3r_us "$c3r"), no fill read)" || f "$inp: TL_X3_COV=1: ring not covered (x3r_cov=$(kv x3r_cov "$c3r") x3_rfill_n=$(kv x3_rfill_n "$c3r"))"
  fi
  TL_XE=3 TL_X3_COV=1 TL_X3_STRICT=1 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.cb" || f "$inp: TL_X3_COV=1 arrival-order chain run failed"
  cmp -s "$W/$inp.b" "$W/$inp.cb" && echo "xe_x3: $inp: TL_X3_COV=1 arrival order: chain identical" || f "$inp: the TL_X3_COV=1 arrival-order chain differs"
"""
assert anchor in s; s=s.replace(anchor, anchor+add,1)
old="""# is read), in both orders.
"""
new="""# is read), in both orders.
# TL_X3_COV=1 (src-tl/xe/xe_x3r.tl: the ring loaded whole once an epoch, so
# coverage holds under TL_XE=3) with TL_X3_STRICT=1 on every input: its
# chain TL_XE=3's in both orders, and where no cache drop happens covered
# with no fill read (x3r_cov=1, x3_rfill_n 0).
"""
assert old in s; s=s.replace(old,new,1)
open(p,'w').write(s)
