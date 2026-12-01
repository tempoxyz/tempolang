// expect: exit 3
// A program that reads calldepth() keeps every depth count (tl0c/gen.tl
// t0_depth_free: none of its functions is depth-free), so this acyclic
// chain reads the depth real calls give: main counts one, and f and g,
// inlined, add their inline levels (S_CALLDEPTH: 1 + 2). Were main
// depth-free it would read 2.
fn g(x: u64) -> u64 { return calldepth() + x; }
fn f(x: u64) -> u64 { return g(x) + 0; }
fn main() -> u64 { return f(0); }
@legacy;
