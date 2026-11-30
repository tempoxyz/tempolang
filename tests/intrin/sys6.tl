// tests/intrin/sys6.tl: syscall6's instruction sequence (tl0c/gen.tl).
// One syscall6 whose seven arguments are distinct 64-bit constants;
// tests/intrin/sys6.sh finds them in the built ELF, each loaded into rax
// and pushed, then the pops that move them to r9, r8, r10, rdx, rsi, rdi
// and rax, then syscall. The number is no syscall: -ENOSYS at run time.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> u64 {
    let r = syscall6(12302652060662169617, 12302652060662169618, 12302652060662169619, 12302652060662169620, 12302652060662169621, 12302652060662169622, 12302652060662169623);
    if r != 18446744073709551578 {
        exit(1);
    }
    exit(0);
    return 0;
}
