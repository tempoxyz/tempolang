// tests/intrin/path.tl: open (2), rename (82), unlink (87), access (21),
// chdir (80), stat (4) and fstat (5) against their contracts
// (src-tl/tl0c/intrinsics.tl): 4096 bytes at each path, 144 at st. A path
// of 4096 bytes with no NUL ending at the guard page gives -ENAMETOOLONG
// (the kernel read PATH_MAX bytes and stopped); the same 4095 bytes give
// -EFAULT (it reads all 4096: the contract is tight). Nothing is created,
// renamed or removed.
@trusted("differential tests of the kernel's syscall contracts: raw sites on purpose");

fn main() -> u64 {
    // pb: a page of 'a', no NUL, ending at the guard page
    let pb = gbuf(4096);
    fill(pb, 4096, 'a');
    // root: "/" and its NUL, ending at the guard page
    let root = gbuf(2);
    store8(root, '/');
    // open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY, 0)
    eq_(2, 1, syscall6(2, pb, 589824, 0, 0, 0, 0), ENAMETOOLONG);
    tight(2, 2, syscall6(2, pb + 1, 589824, 0, 0, 0, 0));
    let fd = ok_(2, 3, syscall6(2, root, 589824, 0, 0, 0, 0));
    // rename(from, to): each path read to PATH_MAX
    eq_(82, 1, syscall6(82, pb, root, 0, 0, 0, 0), ENAMETOOLONG);
    eq_(82, 2, syscall6(82, root, pb, 0, 0, 0, 0), ENAMETOOLONG);
    tight(82, 3, syscall6(82, pb + 1, root, 0, 0, 0, 0));
    tight(82, 4, syscall6(82, root, pb + 1, 0, 0, 0, 0));
    // unlink(path)
    eq_(87, 1, syscall6(87, pb, 0, 0, 0, 0, 0), ENAMETOOLONG);
    tight(87, 2, syscall6(87, pb + 1, 0, 0, 0, 0, 0));
    // access(path, F_OK)
    eq_(21, 1, syscall6(21, pb, 0, 0, 0, 0, 0), ENAMETOOLONG);
    tight(21, 2, syscall6(21, pb + 1, 0, 0, 0, 0, 0));
    eq_(21, 3, syscall6(21, root, 0, 0, 0, 0, 0), 0);
    // chdir(path)
    eq_(80, 1, syscall6(80, pb, 0, 0, 0, 0, 0), ENAMETOOLONG);
    tight(80, 2, syscall6(80, pb + 1, 0, 0, 0, 0, 0));
    eq_(80, 3, syscall6(80, root, 0, 0, 0, 0, 0), 0);
    // stat(path, st): 144 bytes at st, all written
    let st = gbuf(144);
    eq_(4, 1, syscall6(4, root, st, 0, 0, 0, 0), 0);
    // st_mode (offset 24) is a directory's (S_IFDIR 0x4000)
    yes(4, 2, (load8(st + 25) & 240) == 64, load8(st + 25));
    tight(4, 3, syscall6(4, root, st + 1, 0, 0, 0, 0));
    eq_(4, 4, syscall6(4, pb, st, 0, 0, 0, 0), ENAMETOOLONG);
    tight(4, 5, syscall6(4, pb + 1, st, 0, 0, 0, 0));
    // fstat(fd, st)
    let st2 = gbuf(144);
    eq_(5, 1, syscall6(5, fd, st2, 0, 0, 0, 0), 0);
    yes(5, 2, (load8(st2 + 25) & 240) == 64, load8(st2 + 25));
    tight(5, 3, syscall6(5, fd, st2 + 1, 0, 0, 0, 0));
    return finish();
}
