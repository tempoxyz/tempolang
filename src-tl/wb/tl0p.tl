// tl0p: tl0's generated front end with its tables built in
// (src-tl/wb/gen/tl0.tl, which wb emit writes from src-tl/wb/lang/tl0.syn;
// docs/WORKBENCH.md): the same engine as wb, no .syn read at run time.
//
//   tl0p check < PROG     "ok TOKENS NODES", or the parse error
//   tl0p parse < PROG     the tree, as an ATerm
//   tl0p print < PROG     the tree printed back, every token on its line

var tp_cmds: [u8; 32] = "check parse print ";

@total fn tp_is(a: u64, o: u64, l: u64) -> u64 {
    if a > 140737488355328 || o > 32 || l > 8 {
        return 0;
    }
    let j = 0;
    while j < l && j < 8 fuel 8 {
        let x = o + j;
        if x >= 32 || load8(a + j) != tp_cmds[x] {
            return 0;
        }
        j = j + 1;
    }
    return load8(a + l) == 0;
}

fn main() -> u64 {
    if argc() < 2 {
        exit(2);
    }
    let cmd = sys_argv(1);
    wg_embed();
    read_all();
    wl_lex();
    let r = wp_parse();
    wq_init();
    if tp_is(cmd, 0, 5) {
        put('o');
        put('k');
        put(' ');
        put_num(n_wt);
        put(' ');
        put_num(n_wn);
        put('\n');
    } else if tp_is(cmd, 6, 5) {
        wd_node(WQ_DEPTH, r);
        put('\n');
    } else if tp_is(cmd, 12, 5) {
        wq_keep = 1;
        wq_node(WQ_DEPTH, r, 0);
        wq_finish();
    } else {
        exit(2);
    }
    flush();
    return 0;
}
