// A declared span array whose address escapes (bufaddr) could be written
// raw, bypassing the store check: rejected at the declaration.
// tl0c: error 65 line 4.
@span(32) var g_tab: [u64; 4];

fn main() -> u64 {
    let a = bufaddr(g_tab);
    return a & 0;
}
