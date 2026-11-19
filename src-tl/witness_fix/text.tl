var wf_s0_text: [u8; 53] = "witness-fix: rejected input, child, RPC or capacity\n";

// Private bounded text/record layer. Ethereum keys and values stay hex text;
// only block heights/counts/IDs enter u64, with explicit overflow rejection.
const WF_CAP = 8388608;
const WF_ITEMS = 4096;
const WF_SLOTS = 16384;
const WF_FILES = 16;
var wf_heap: u64;
var wf_hp: u64;
var wf_buf: u64;
@capacity(WF_CAP, fatal) var wf_n: u64;
var wf_scan: u64;
var wf_size: u64;
var wf_pos: u64;
var wf_ls: u64;
var wf_le: u64;
var wf_nf: u64;
var wf_fp: [u64; 8];
var wf_fl: [u64; 8];
var wf_digits: [u8; 64];
var wf_number: [u8; 8];
var wf_record: [u8; 152];
fn wf_die(code: u64) -> u64 {
    // No response bodies, command arguments or URL credentials in diagnostics.
    let p = bufaddr(wf_s0_text);
    syscall6(1, 2, p, 52, 0, 0, 0);
    return rt_fatal(code);
}
fn wf_alloc(n: u64) -> u64 {
    if n > 134217728 || wf_hp > 134217728 - n { wf_die(3); }
    let p = wf_heap + wf_hp;
    wf_hp = wf_hp + n;
    return p;
}
fn wf_strlen(p: u64) -> u64 {
    let n = 0;
    while n < WF_CAP && load8(p + n) != 0 fuel WF_CAP { n = n + 1; }
    if n == WF_CAP { wf_die(3); }
    return n;
}
// All production callers copy between distinct allocations. ex_copy_s is
// forward word/tail copy, not memmove for overlapping destination > source.
fn wf_copy(d: u64, s: u64, n: u64) -> u64 {
    if n > WF_CAP { wf_die(3); }
    return ex_copy_s(d, s, n);
}
fn wf_dup(s: u64, n: u64) -> u64 {
    if n > WF_CAP { wf_die(3); }
    let p = wf_alloc(n + 1); wf_copy(p, s, n); store8(p + n, 0); return p;
}
fn wf_eq(a: u64, b: u64) -> u64 {
    let n = wf_strlen(a);
    if wf_strlen(b) != n { return 0; }
    return wfb_equal(a, b, n);
}
fn wf_c(c: u64) -> u64 {
    if wf_n >= WF_CAP { wf_die(3); }
    store8(wf_buf + wf_n, c); wf_n = wf_n + 1; return 0;
}
fn wf_bytes(p: u64, n: u64) -> u64 {
    if n > WF_CAP { wf_die(3); }
    let end = wfb_append(wf_buf, WF_CAP, wf_n, p, n);
    if end > WF_CAP { wf_die(3); }
    wf_n = end; return 0;
}
fn wf_text(p: u64) -> u64 { return wf_bytes(p, wf_strlen(p)); }
fn wf_save() -> u64 { return wf_dup(wf_buf, wf_n); }
fn wf_num(v: u64, base: u64) -> u64 {
    let n = wfb_format(bufaddr(wf_digits), 64, v, base);
    if n == U64_ALL { wf_die(2); }
    return wf_bytes(bufaddr(wf_digits), n);
}
fn wf_decimal(p: u64) -> u64 {
    let n = wf_strlen(p);
    if wfb_decimal(p, n, bufaddr(wf_number)) != 0 { wf_die(2); }
    return load64(bufaddr(wf_number));
}

fn wf_hex(p: u64, n: u64) -> u64 {
    if wf_strlen(p) != n || n > WF_CAP { wf_die(2); }
    if wfb_hex(p, n) != 0 { wf_die(2); }
    return p;
}
fn wf_addr(p: u64) -> u64 {
    if wfb_address(p, wf_strlen(p)) != 0 { wf_die(2); }
    return p;
}
fn wf_line() -> u64 {
    if wf_pos >= wf_size { return 0; }
    let next = wfb_line(wf_scan, wf_size, wf_pos, bufaddr(wf_record));
    if next == U64_ALL { wf_die(2); }
    wf_ls = load64(bufaddr(wf_record)); wf_le = next; wf_pos = next;
    wf_nf = load64(bufaddr(wf_record) + 16);
    let i = 0;
    while i < wf_nf && i < 8 fuel 8 {
        wf_fp[i] = wf_scan + load64(bufaddr(wf_record) + 24 + i * 16);
        wf_fl[i] = load64(bufaddr(wf_record) + 32 + i * 16);
        i = i + 1;
    }
    return 1;
}
fn wf_field(i: u64) -> u64 {
    if i >= wf_nf || i >= 8 { wf_die(2); }
    return wf_dup(wf_fp[i], wf_fl[i]);
}
fn wf_tag(c: u64) -> u64 {
    return wf_nf > 0 && wf_fl[0] == 1 && load8(wf_fp[0]) == c;
}

@legacy;
