# IFACE search log

Rule (Georgios, Dec 1 18:45 PST): on a <~1% plateau, switch optimizer kind (model, strategy or context); stop only when every kind plateaus from the same best.

| date | metric | before | after | commit/box | optimizer (model, strategy, context) |
|---|---|---|---|---|---|

## x3_imp on public-mix (Dec 1)
- E1 profile (ae0524e70, 8,998 tx/s, PROV=3, no callchains): v2l_slo 21.6% of L.
- x3_imp_us = x3_l_ius = imp_execute of the general segment, not a state import.
- v2l_slo callers: v2l_*_scan (non-owner readers only), v2l_it_slots via d3_any_stored/d3_stored_left (unknown stored root), v2q_scan via d3h_build/d3h_tokchk, d3e_rebuild.
- Next: callchain on L over the cold window with counters d3_n_unk, d3_n_kpops, v2lu_rebuilds; then A/B N=3 vs default disk3.
