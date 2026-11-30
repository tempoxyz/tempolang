// placeholder x86 side until x86s.tl lands
fn tvx86_run(i: u64) -> u64 {
    tvc_out(TVC_X86, TVO_SKIP, 1);
    return 0;
}

fn tvx86_rname(c: u64) -> u64 {
    put('?');
    return 0;
}
