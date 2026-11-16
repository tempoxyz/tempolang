// net/peers.tl's accept path must not grow memory per connection: an
// unauthenticated peer that connects, sends a peer-key frame and hangs up,
// 300 times, may cost at most one handshake state in total (the arena is
// never freed, so a per-connection allocation is a remote out-of-memory
// crash). Loopback TCP on 127.0.0.1:0 (port from getsockname).

var na_sa: [u8; 16];
var na_len: [u8; 8];
var na_ns: [u8; 8] = "tl-acc";
var na_frame: [u8; 40];

fn na_key(dst: u64, seed: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, (seed * 41 + i * 3 + 1) & 255);
        i = i + 1;
    }
    return 0;
}

fn main() -> u64 {
    let sk = arena_alloc(32);
    na_key(sk, 1);
    let keys = arena_alloc(32 * NP_MAX);
    let i = 0;
    while i < 4 fuel 4 {
        na_key(keys + 32 * i, 10 + i);
        i = i + 1;
    }
    npv_init(sk, bufaddr(na_ns), 6, keys, 4, 0);
    np_lfd = sk_listen(2130706433, 0);
    if np_lfd == U64_ALL {
        put('F'); put(' '); put('l'); put(10); flush();
        return 1;
    }
    na_len[0] = 16;
    syscall6(51, np_lfd, bufaddr(na_sa), bufaddr(na_len), 0, 0, 0);
    let port = na_sa[2] * 256 + na_sa[3];
    na_frame[0] = 32;
    na_key(bufaddr(na_frame) + 1, 99);
    let a0 = arena_alloc(8);
    let n = 0;
    let rej = 0;
    while n < 300 fuel 300 {
        let fd = sk_connect(2130706433, port);
        if fd != U64_ALL {
            sk_write_all(fd, bufaddr(na_frame), 33);
            sys_close(fd);
            // the connection waits in a pending slot until its frame is read
            let r0 = np_rejects;
            np_accept();
            let t = 0;
            while np_rejects == r0 && t < 40 fuel 40 {
                np_poll(25);
                t = t + 1;
            }
            rej = rej + np_rejects - r0;
        }
        n = n + 1;
    }
    let a1 = arena_alloc(8);
    let grew = a1 - a0;
    put('a'); put('c'); put('c'); put('e'); put('p'); put('t'); put(' ');
    put_num(rej); put(' ');
    if grew <= 65536 && rej == 300 {
        put('o'); put('k'); put(10);
        flush();
        return 0;
    }
    put('F'); put('A'); put('I'); put('L'); put(' '); put_num(grew); put(10);
    flush();
    return 1;
}
@legacy;
