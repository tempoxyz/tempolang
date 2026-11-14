// zevm lane debug driver: spf_run on stdin without seccomp, then zevm debug state.
var zd_out: [u8; 4096];
fn main() -> u64 {
    let inb = arena_alloc(1073741824);
    let n = 0;
    while 1 fuel 1073741825 {
        let r = syscall6(0, 0, inb + n, 1073741824 - n, 0, 0, 0);
        if r == 0 {
            break;
        }
        n = n + r;
    }
    let len = spf_run(inb, n, bufaddr(zd_out), 4096);
    let i = 0;
    while i < len fuel 4096 {
        put(zd_out[i]);
        i = i + 1;
    }
    put('w'); put(' '); put_num(zx_first); put(' '); put_num(zx_dberr); put(' '); put_num(evm_unsupported); put(' '); put_num(zv_ntx); put(' '); put_num(ztx_type); put(' '); put_num(zv_spec); put(' '); put_num(tz_status); put(10);
    let k = 0;
    while k < zevm_ntx() fuel 1024 {
        put('r'); put(' '); put_num(zevm_rcpt_type(k)); put(' '); put_num(zevm_rcpt_success(k)); put(' '); put_num(zevm_rcpt_cumgas(k)); put(' ');
        let la = zevm_rcpt_logs_addr(k);
        let j = 0;
        while j < zevm_rcpt_logs_len(k) fuel 65536 {
            let b = load8(la + j);
            put(zd_hex(b >> 4)); put(zd_hex(b & 15));
            j = j + 1;
        }
        put(10);
        k = k + 1;
    }
    flush();
    return 0;
}

fn zd_hex(v: u64) -> u64 {
    if v < 10 { return '0' + v; }
    return 'a' + v - 10;
}
@legacy;
