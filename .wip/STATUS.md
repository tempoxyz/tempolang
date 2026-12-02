# roots/poolcopy-wip status

Local commit on origin/main 1d10fa441: fabe64ea3 (tree f4b6040cd), one commit; the box is gone.
This branch holds the same file contents (src-tl/store/state_r3.tl, src-tl/xe/xe_r3p_mem.tl,
src-tl/tests/xe_r3p.tl, src-tl/tests/xe_r3p.run, src-tl/drivers/node_state_full.tl,
tests/node/state_full/run.sh, docs/engine/r3.md) on an older main (87034f837); the
docs/ARCHITECTURE.md hunk (the sr3_memfd and sr3_mapsh trusted-table rows) is in
.wip/poolcopy-architecture.diff: apply it and delete .wip/ before landing.

Gate on that tree, all passed: scorecard --check, meter --check, bootstrap, GROUP=core
ONLY=insns_mono (20/0), GROUP=state_full (3/0), tests/store/r3_dst.sh, tests/store/v3_r3p.sh,
GROUP=disk ONLY=state_disk (2/0), the six validator builds. GROUP=xe: 144 passed, 2 failed
(xe_raw admc and xe_fin lone run: devnet timing on a box running three gates); each passed when
run alone (ONLY=xe_raw, ONLY=xe_fin).

Commit message:

feat(store): the r3 pool dropped while forked workers run (TL_FULL_R3_DROP)

With TL_FULL_R3_DROP=1 (default 0), each r3 start with forked workers
copies what xe/xe_r3p_mem.tl's provider answers from into a region mapped
shared once at startup (xpm_cx_build: every trie's leaves in key order with
keys and value bytes, its branches' cached 33-byte references in pre-order
and a directory per trie of 64 leaves or more), so the workers answer
exactly as the tries do, and store/state_r3.tl frees the node pool's pages
right after the fork (sr3_pool_drop: the memfd emptied by ftruncate to 0
and back through sr3_memfd, and mapped shared over the pool again up to
its high-water mark). Every reader of the tries rebuilds them from the
tables (st_compact) through sr3_mm_root: a reader's catch-up (proofs that
fall back, snapshot images) keeps them for the rest of the process
(Sr3Tries.Kept), the memory cap's restart drops them again. The inline engine
keeps the tries.

Tests: src-tl/tests/xe_r3p.tl mode 3 (copy against tries on 200,000 random
questions after rooted blocks, every answer kind; canary 3, a copy's NODE
answer off by a bit, must fail), modes 4 and 6 (modes 0 and 2 answered
from the copy), mode 5 (mode 1's costs from the copy); the state_full
defer and proof runs with TL_FULL_R3_DROP=1 at 2 and 4 workers, with cap
restarts and inline, every root against state_root_full.