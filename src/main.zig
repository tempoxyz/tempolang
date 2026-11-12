//! tlc: the tl-ledger compiler.
//!
//!   tlc check <file.tl>             check, print diagnostics, exit 1 on rejection
//!   tlc gen <file.tl> <out.zig>     check, then emit Zig (refuses rejected programs)

const std = @import("std");
const tl = @import("tl.zig");

fn usage() noreturn {
    std.debug.print("usage: tlc check <file.tl> | tlc gen <file.tl> <out.zig>\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) usage();
    const cmd = args[1];
    const path = args[2];
    const is_gen = std.mem.eql(u8, cmd, "gen");
    if (!is_gen and !std.mem.eql(u8, cmd, "check")) usage();
    if (is_gen and args.len != 4) usage();

    const src = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| {
        std.debug.print("{s}: cannot read: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
    var d: tl.diag.Diag = undefined;
    const prog = tl.parse.parse(arena, src, &d) catch |err| switch (err) {
        error.ParseFailed => {
            std.debug.print("{s}:{f}\n", .{ path, d });
            std.process.exit(1);
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    const res = try tl.check.check(arena, &prog);
    for (res.diags) |x| std.debug.print("{s}:{f}\n", .{ path, x });
    if (!res.ok()) {
        std.debug.print("{s}: rejected ({d} error(s))\n", .{ path, res.diags.len });
        std.process.exit(1);
    }
    if (!is_gen) {
        std.debug.print("{s}: ok: {d} ops, {d} alias cases, {d} paths, {d} proof obligations discharged\n", .{
            path, res.stats.ops, res.stats.alias_cases, res.stats.paths, res.stats.obligations,
        });
        return;
    }
    const code = try tl.codegen.generate(arena, &prog, std.fs.path.basename(path));
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = code }) catch |err| {
        std.debug.print("{s}: cannot write: {s}\n", .{ args[3], @errorName(err) });
        std.process.exit(1);
    };
}
