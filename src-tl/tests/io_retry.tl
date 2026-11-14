// io_retry: rt.tl's read_all and flush on a non-blocking pipe (another
// process sharing the descriptor can make it so), where read and write
// return EAGAIN or short counts while the other end is slow. Both must
// loop until every byte is through. Build: rt.tl sys.tl tests/io_retry.tl.
//
//   io_retry read    a child writes 100000 bytes after 200 ms
//   io_retry write   a child reads 300000 bytes after 200 ms
//
// Exit 0 on success; 1 wrong bytes; 2 (rt.tl's exit) a read or write error.

const IO_N_READ = 100000;
const IO_N_WRITE = 300000;
var io_arg: [u8; 16];

fn io_sleep_ms(ms: u64) -> u64 {
    let ts = arena_alloc(16);
    store64(ts, 0);
    store64(ts + 8, ms * 1000000);
    syscall6(35, ts, 0, 0, 0, 0, 0);
    return 0;
}

fn io_nonblock(fd: u64) -> u64 {
    let fl = syscall6(72, fd, 3, 0, 0, 0, 0);
    syscall6(72, fd, 4, fl | 2048, 0, 0, 0);
    return 0;
}

fn io_pipe() -> u64 {
    let fds = arena_alloc(8);
    if syscall6(SYS_PIPE2, fds, 0, 0, 0, 0, 0) != 0 {
        exit(4);
    }
    return load64(fds);
}

fn io_read_test() -> u64 {
    let fds = io_pipe();
    let rfd = fds & 4294967295;
    let wfd = fds >> 32;
    let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        sys_close(rfd);
        io_sleep_ms(200);
        let buf = arena_alloc(IO_N_READ);
        let i = 0;
        while i < IO_N_READ fuel IO_N_READ {
            store8(buf + i, i % 251);
            i = i + 1;
        }
        let k = 0;
        while k < IO_N_READ fuel IO_N_READ {
            // Small pieces, with pauses, so the reader sees EAGAIN often.
            let n = IO_N_READ - k;
            if n > 7000 {
                n = 7000;
            }
            let r = syscall6(SYS_WRITE, wfd, buf + k, n, 0, 0, 0);
            if slt(r, 0) == 1 {
                exit(5);
            }
            k = k + r;
            io_sleep_ms(2);
        }
        exit(0);
    }
    sys_close(wfd);
    syscall6(SYS_DUP2, rfd, 0, 0, 0, 0, 0);
    io_nonblock(0);
    read_all();
    if sys_wait(pid) != 0 {
        return 1;
    }
    if len != IO_N_READ {
        return 1;
    }
    let i = 0;
    while i < IO_N_READ fuel IO_N_READ {
        if src[i] != i % 251 {
            return 1;
        }
        i = i + 1;
    }
    return 0;
}

fn io_write_test() -> u64 {
    let fds = io_pipe();
    let rfd = fds & 4294967295;
    let wfd = fds >> 32;
    let pid = syscall6(SYS_FORK, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        sys_close(wfd);
        io_sleep_ms(200);
        let buf = arena_alloc(65536);
        let total = 0;
        let bad = 0;
        while 1 fuel 1048576 {
            let r = syscall6(SYS_READ, rfd, buf, 65536, 0, 0, 0);
            if r == 0 || slt(r, 0) == 1 {
                break;
            }
            let i = 0;
            while i < r fuel 65536 {
                if load8(buf + i) != (total + i) % 251 {
                    bad = 1;
                }
                i = i + 1;
            }
            total = total + r;
        }
        if bad == 0 && total == IO_N_WRITE {
            exit(0);
        }
        exit(1);
    }
    sys_close(rfd);
    syscall6(SYS_DUP2, wfd, 1, 0, 0, 0, 0);
    sys_close(wfd);
    io_nonblock(1);
    let i = 0;
    while i < IO_N_WRITE fuel IO_N_WRITE {
        put(i % 251);
        i = i + 1;
    }
    flush();
    sys_close(1);
    return sys_wait(pid);
}

fn main() -> u64 {
    let n = argv(1, io_arg, 0, 16);
    if n == 4 && io_arg[0] == 'r' {
        return io_read_test();
    }
    return io_write_test();
}
@legacy;
