// The division facts' arithmetic (safety.tl's sf_dv_room and sf_dc_shape
// call it): pure word functions, proved in Lean against tl0's semantics
// (lean/Tl0/DivFacts.lean; row dv_facts in docs/claims.list), so notrap's
// trusted base leaves this file out. Numbers stand in for consts (65536 is
// region.tl's RG_SMAX, 140737488355329 safety.tl's SF_ADDR_TOP + 1) so the
// Lean side's verbatim copy (lean/examples/div_facts.tl) parses alone.

// The bytes past offset bk * b of a span of at least n bytes, from a known
// q == n / k and the largest d with b + d <= q known, plus one (d1, the
// form of safety.tl's sf_rel_max): k * d when bk <= k <= 65536 and
// 1 <= d <= 2^47, else 0. bk * b + k * d <= k * (b + d) <= k * q <= n, and
// k * d <= 2^63 does not overflow.
@total fn dvf_room(k: u64, bk: u64, d1: u64) -> u64 {
    if k < bk || k > 65536 || d1 < 2 || d1 > 140737488355329 {
        return 0;
    }
    return k * (d1 - 1);
}

// A down cursor's trip bound: X steps down by st >= 1 from X <= R, and a
// trip needs X > k * q with q == R / k, so a trip after t others has
// k * q + t * st < R, t * st < R - k * q <= k - 1: at most
// ceil((k - 1) / st) trips (0 when k or st is 0).
@total fn dvf_trips(k: u64, st: u64) -> u64 {
    if k == 0 || st == 0 {
        return 0;
    }
    let b = (k - 1) / st;
    if (k - 1) % st != 0 {
        b = b + 1;
    }
    return b;
}
