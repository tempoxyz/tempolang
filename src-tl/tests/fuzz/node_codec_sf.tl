// node_codec's copy of the sf_exec.tl stub src-tl/node/sources.sh writes
// for STATE_FILES=full builds (a temp file there).
@trusted("fuzz harness: test code under src-tl/tests, run by the fuzzer under TL_ASAN (tests/fuzz)") fn sf_exec_full() -> u64 { na_full_state = 1; return 0; }
