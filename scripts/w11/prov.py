
def rep(p,a,b):
    s=open(p).read(); assert s.count(a)==1,(p,s.count(a),a[:60]); open(p,'w').write(s.replace(a,b))
r3='src-tl/node/state_disk3_r3.tl'
rep(r3,"""// v3p_pmode: 0 kept buckets and branch answers, 3 as before them).""","""// v3p_pmode: 3, the default, the provider before kept buckets; 0 kept
// buckets and branch answers, off by default: docs/engine/r3.md).""")
rep(r3,"""// The provider under r3 (store/v3_r3p.tl v3p_pmode): 0 (default) each worker
// keeps the bucket it read and answers below a bucket with the branch of its
// leaves; bit 0 keeps none, bit 1 answers with the leaves (r3 inserts and
// hashes every one, as before).""","""// The provider under r3 (store/v3_r3p.tl v3p_pmode): 3 (default) keeps no
// bucket and answers below a bucket with the leaves (r3 inserts and hashes
// every one); 0 each worker keeps the bucket it read and answers below a
// bucket with the branch of its leaves (bit 0 keeps none, bit 1 answers with
// the leaves). 0 was the default from #934 to here, and cost xe over disk3
// 42% at 10 GiB on the bench box (docs/engine/r3.md "Cold buckets"), so it
// is off until an N=3 bench-box A/B on the row config wins.""")
rep(r3,"""    v3p_pmode = d3s_env(bufaddr(d3s_k_prov), 14, n, 0) & 3;""","""    v3p_pmode = d3s_env(bufaddr(d3s_k_prov), 14, n, 3) & 3;""")
d='docs/engine/r3.md'
rep(d,"""TL_D3_R3_PROV (v3p_pmode): 0 the default; bit 0 keeps no leaves, bit 1
answers LEAVES as before; 3 is the provider before this change.""","""TL_D3_R3_PROV (v3p_pmode): 3, the default, is the provider before this
change; 0 keeps leaves and answers branches; bit 0 keeps no leaves, bit 1
answers LEAVES as before. 0 was the default from #934 (0e55682b4) until it
cost xe over disk3 42% at 10 GiB on the row config (bench box, m4-metal-large
AMS, bloat10gf, d3run TL_XE_SRC=1, 150k offered, interleaved, unverified
throughput runs): d58a6ff0f 97,851 tx/s and 64.6 us/tx, 0e55682b4 56,321 and
106.5; main 4f467703a TL_D3_R3_PROV=3 / 0 / 3: 100,050 / 56,445 / 98,525
tx/s, 62.7 / 105.5 / 64.8 us/tx. It is off until an N=3 bench-box A/B on the
row config (10 and 75 GiB, Rust-replayed) wins; the multi-region bench sets
TL_D3_R3_PROV=0.""")
dd='docs/engine/disk3.md'
rep(dd,"""(store/v3_r3p.tl; below a bucket each worker keeps the leaves it read and answers with
  their branch, TL_D3_R3_PROV, docs/engine/r3.md "Cold buckets")""","""(store/v3_r3p.tl; with TL_D3_R3_PROV=0, off by default, below a bucket each worker keeps the
  leaves it read and answers with their branch, docs/engine/r3.md "Cold buckets")""")
