// Static ELF64 writer in tl0 (link after rt.tl): the exact bytes of
// stage0's Gen::elf (src/tl0/mod.rs). Names are prefixed elf_.
//
// API. tl0 passes only u64 values, so the inputs are globals this file owns:
// the caller fills elf_code[0..elf_code_len] with machine code,
// elf_data[0..elf_data_len] with the initialized bytes of the RW segment,
// sets elf_data_size to the RW segment's memory size, then calls
// elf_write(), which emits the whole file through rt.tl's put(); the
// caller flushes. A tl0 compiler emits straight into elf_code/elf_data.
//
// Layout: ELF header (64 bytes), two PT_LOAD headers (56 bytes each), so
// code starts at file offset 176 and the entry point is 0x400000 + 176.
//   PT_LOAD R+X: offset 0, vaddr 0x400000, filesz = memsz = 176 + code len.
//   PT_LOAD RW:  offset data_off = (176 + code len) rounded up to 4096,
//                vaddr 0x10000000, filesz = data len,
//                memsz = max(elf_data_size, data len) rounded up to 8.
// Then the code, zeros up to data_off, the data.
//
// Large zero arrays. The kernel charges a PT_LOAD's zero pages (its memsz
// past filesz) against the commit limit at exec, so under
// vm.overcommit_memory=0 a binary whose globals reach past RAM + swap (the
// full-state validator's r3 pool alone is 16 GiB) fails execve with ENOMEM
// and dies with SIGSEGV before _start. When the RW segment's zero part past
// the page holding the data's end is ELF_LAZY_MIN bytes or more, that part
// leaves the PT_LOAD (memsz stops at that page) and a stub after the code
// (ELF_STUB bytes and its message, inside the R+X segment) is the entry: it
// maps the part at its same addresses, MAP_PRIVATE | MAP_ANONYMOUS |
// MAP_NORESERVE | MAP_FIXED_NOREPLACE, which is not charged, zeroes the
// registers it used and jumps to _start (the code's first byte). Every
// address and every code byte before the stub stay as they were. If the
// mapping fails (or lands anywhere else) it writes elf_lz_msg to stderr and
// exits 113 (not 125, which git bisect run reads as skip and timeout(1) uses
// for itself). The kernel puts start_brk just past the shortened PT_LOAD,
// inside the mapped range: no brk VMA exists at exec, so the mapping does
// not collide, and the runtime never calls brk(2), but a brk would fail.
// Smaller programs are written exactly as before.

const ELF_HDR = 176;
const ELF_TEXT_BASE = 0x400000;
const ELF_DATA_BASE = 0x10000000;
const ELF_PAGE = 4096;
const ELF_CODE_CAP = 16777216;
const ELF_DATA_CAP = 4194304;
const ELF_LAZY_MIN = 67108864;   // 64 MiB of zero pages and more are mapped by the stub
const ELF_STUB = 108;            // the stub's code bytes; its message follows
const ELF_LZ_MSGN = 64;

var elf_code: [u8; ELF_CODE_CAP];
var elf_code_len: u64;
var elf_data: [u8; ELF_DATA_CAP];
var elf_data_len: u64;
var elf_data_size: u64;
var elf_lz_msg: [u8; 64] = "tl: cannot map the large zero arrays (mmap MAP_NORESERVE failed)";

@total fn elf_u8(v: u64) -> u64 {
    put(v & 255);
    return 0;
}

@total fn elf_u16(v: u64) -> u64 {
    elf_u8(v);
    elf_u8(v >> 8);
    return 0;
}

@total fn elf_u32(v: u64) -> u64 {
    elf_u16(v & 0xffff);
    elf_u16(v >> 16);
    return 0;
}

@total fn elf_u64(v: u64) -> u64 {
    elf_u32(v & 0xffffffff);
    elf_u32(v >> 32);
    return 0;
}

// n zero bytes.
@total fn elf_zeros(n: u64) -> u64 {
    let i = 0;
    if n > ELF_PAGE {
        rt_fatal(1);
    }
    while i < n fuel ELF_PAGE {
        put(0);
        i = i + 1;
    }
    return 0;
}

// x rounded up to a multiple of m.
fn elf_round(x: u64, m: u64) -> u64 {
    if x > 281474976710656 || m == 0 || m > 1048576 {
        rt_fatal(1);
    }
    return (x + m - 1) / m * m;
}

@total fn elf_phdr(flags: u64, off: u64, vaddr: u64, filesz: u64, memsz: u64) -> u64 {
    elf_u32(1);
    elf_u32(flags);
    elf_u64(off);
    elf_u64(vaddr);
    elf_u64(vaddr);
    elf_u64(filesz);
    elf_u64(memsz);
    elf_u64(ELF_PAGE);
    return 0;
}

// The stub (see "Large zero arrays"): mmap(ELF_DATA_BASE + keep, lazy,
// PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE |
// MAP_FIXED_NOREPLACE, -1, 0); on that address, zero the registers it used
// and jmp to the code's first byte; otherwise write(2, message) and
// exit(113). ELF_STUB bytes of code, then the message and a newline.
fn elf_stub(keep: u64, lazy: u64) -> u64 {
    if keep > ELF_DATA_CAP || elf_code_len > ELF_CODE_CAP {
        rt_fatal(1);
    }
    elf_u8(0xbf);                       // mov edi, ELF_DATA_BASE + keep
    elf_u32(ELF_DATA_BASE + keep);
    elf_u8(0x48);                       // movabs rsi, lazy
    elf_u8(0xbe);
    elf_u64(lazy);
    elf_u8(0xba);                       // mov edx, PROT_READ | PROT_WRITE
    elf_u32(3);
    elf_u8(0x41);                       // mov r10d, 0x104022: the flags
    elf_u8(0xba);
    elf_u32(0x104022);
    elf_u8(0x49);                       // mov r8, -1: no fd
    elf_u8(0xc7);
    elf_u8(0xc0);
    elf_u32(0xffffffff);
    elf_u8(0x45);                       // xor r9d, r9d: offset 0
    elf_u8(0x31);
    elf_u8(0xc9);
    elf_u8(0xb8);                       // mov eax, 9 (mmap); syscall
    elf_u32(9);
    elf_u8(0x0f);
    elf_u8(0x05);
    elf_u8(0x48);                       // cmp rax, rdi; jne the failure (+24)
    elf_u8(0x39);
    elf_u8(0xf8);
    elf_u8(0x75);
    elf_u8(24);
    elf_u8(0x31);                       // xor eax, eax; xor edx, edx
    elf_u8(0xc0);
    elf_u8(0x31);
    elf_u8(0xd2);
    elf_u8(0x31);                       // xor esi, esi; xor edi, edi
    elf_u8(0xf6);
    elf_u8(0x31);
    elf_u8(0xff);
    elf_u8(0x45);                       // xor r8d, r8d; xor r10d, r10d
    elf_u8(0x31);
    elf_u8(0xc0);
    elf_u8(0x45);
    elf_u8(0x31);
    elf_u8(0xd2);
    elf_u8(0x31);                       // xor ecx, ecx; xor r11d, r11d (syscall's)
    elf_u8(0xc9);
    elf_u8(0x45);
    elf_u8(0x31);
    elf_u8(0xdb);
    elf_u8(0xe9);                       // jmp _start: back over the code and 72 stub bytes
    elf_u32(4294967296 - (elf_code_len + 72));
    elf_u8(0xb8);                       // the failure: mov eax, 1 (write); mov edi, 2
    elf_u32(1);
    elf_u8(0xbf);
    elf_u32(2);
    elf_u8(0x48);                       // lea rsi, [rip + 19]: the message
    elf_u8(0x8d);
    elf_u8(0x35);
    elf_u32(19);
    elf_u8(0xba);                       // mov edx, its length; syscall
    elf_u32(ELF_LZ_MSGN + 1);
    elf_u8(0x0f);
    elf_u8(0x05);
    elf_u8(0xb8);                       // mov eax, 60 (exit); mov edi, 113; syscall
    elf_u32(60);
    elf_u8(0xbf);
    elf_u32(113);
    elf_u8(0x0f);
    elf_u8(0x05);
    let i = 0;
    while i < ELF_LZ_MSGN fuel ELF_LZ_MSGN {
        elf_u8(elf_lz_msg[i]);
        i = i + 1;
    }
    elf_u8(10);
    return 0;
}

fn elf_write() -> u64 {
    if elf_code_len > ELF_CODE_CAP {
        rt_fatal(90);
    }
    if elf_data_len > ELF_DATA_CAP {
        rt_fatal(91);
    }
    let dl = elf_data_len;
    if dl > ELF_DATA_CAP {
        rt_fatal(91);
    }
    let memsz = elf_data_size;
    if memsz < dl {
        memsz = dl;
    }
    // the zero pages past the page holding the data's end, when the stub
    // maps them (see "Large zero arrays"), else 0
    let keep = elf_round(dl, ELF_PAGE);
    let top = elf_round(memsz, ELF_PAGE);
    let lazy = 0;
    if top > keep && top - keep >= ELF_LAZY_MIN {
        lazy = top - keep;
    }
    let stub = 0;
    let entry = ELF_TEXT_BASE + ELF_HDR;
    if lazy != 0 {
        stub = ELF_STUB + ELF_LZ_MSGN + 1;
        entry = ELF_TEXT_BASE + ELF_HDR + elf_code_len;
    }
    let code_end = ELF_HDR + elf_code_len + stub;
    let data_off = elf_round(code_end, ELF_PAGE);
    if data_off < code_end {
        rt_fatal(1);
    }
    // e_ident: magic, ELFCLASS64, little-endian, version 1, SysV ABI, padding.
    elf_u8(0x7f);
    elf_u8('E');
    elf_u8('L');
    elf_u8('F');
    elf_u8(2);
    elf_u8(1);
    elf_u8(1);
    elf_u8(0);
    elf_u64(0);
    elf_u16(2);
    elf_u16(62);
    elf_u32(1);
    elf_u64(entry);
    elf_u64(64);
    elf_u64(0);
    elf_u32(0);
    elf_u16(64);
    elf_u16(56);
    elf_u16(2);
    elf_zeros(6);
    elf_phdr(5, 0, ELF_TEXT_BASE, code_end, code_end);
    if lazy != 0 {
        elf_phdr(6, data_off, ELF_DATA_BASE, dl, keep);
    } else {
        elf_phdr(6, data_off, ELF_DATA_BASE, dl, elf_round(memsz, 8));
    }
    let i = 0;
    while i < elf_code_len fuel ELF_CODE_CAP {
        put(elf_code[i]);
        i = i + 1;
    }
    if lazy != 0 {
        elf_stub(keep, lazy);
    }
    elf_zeros(data_off - code_end);
    i = 0;
    while i < dl fuel ELF_DATA_CAP {
        put(elf_data[i]);
        i = i + 1;
    }
    return 0;
}
@halts("the compiler: a bad program or a full table stops it with its error code");
