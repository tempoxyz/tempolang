@deterministic;
// Stub for builds with STATE_FILES=xe that do not link validator admission
// intake (xe/xe_in.tl), such as scripts/node-follow/build.sh.
@total fn xin_premap() -> u64 { return 0; }
