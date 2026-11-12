const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // tlc, the compiler.
    const tlc = b.addExecutable(.{
        .name = "tlc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(tlc);

    const run_tlc = b.addRunArtifact(tlc);
    if (b.args) |args| run_tlc.addArgs(args);
    b.step("run", "Run tlc: zig build run -- check examples/tip20_core.tl").dependOn(&run_tlc.step);

    // Check and compile examples/tip20_core.tl to Zig at build time. A
    // rejected program fails the build.
    const gen_tip20 = b.addRunArtifact(tlc);
    gen_tip20.addArg("gen");
    gen_tip20.addFileArg(b.path("examples/tip20_core.tl"));
    const tip20_zig = gen_tip20.addOutputFileArg("tip20_core.zig");
    const tip20_module = b.createModule(.{
        .root_source_file = tip20_zig,
        .target = target,
        .optimize = optimize,
    });
    const install_gen = b.addInstallFile(tip20_zig, "gen/tip20_core.zig");
    b.step("gen", "Write the generated Zig to zig-out/gen/").dependOn(&install_gen.step);

    // Tests: checker, canaries, and the deterministic simulation.
    const options = b.addOptions();
    options.addOption(?u64, "seed", b.option(u64, "seed", "Replay one simulation seed"));
    options.addOption(u64, "seeds", b.option(u64, "seeds", "Simulation seeds to run (default 32)") orelse 32);
    options.addOption(u64, "ops", b.option(u64, "ops", "Operations per seed (default 40000)") orelse 40_000);

    const test_module = b.createModule(.{
        .root_source_file = b.path("tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addImport("tip20_core_gen", tip20_module);
    test_module.addImport("build_options", options.createModule());
    const tests = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_tests.step);

    // Optional: differential test against zempo's tip20.zig. zempo's src/ is
    // copied next to a root file so its relative imports resolve in one module.
    if (b.option([]const u8, "zempo", "Path to a zempo checkout: adds the differential test against its tip20.zig")) |zempo_path| {
        const zempo_src: std.Build.LazyPath = .{ .cwd_relative = b.pathJoin(&.{ zempo_path, "src" }) };
        const files = b.addWriteFiles();
        _ = files.addCopyDirectory(zempo_src, "src", .{});
        const zempo_root = files.add("src/tl_zempo_root.zig",
            \\pub const tip20 = @import("tempo/precompiles/tip20.zig");
            \\pub const context = @import("tempo/precompiles/context.zig");
            \\pub const storage = @import("tempo/precompiles/storage.zig");
            \\pub const abi = @import("tempo/abi.zig");
            \\pub const primitives = @import("types/primitives.zig");
            \\
        );
        const zempo_options = b.addOptions();
        zempo_options.addOption(bool, "dev", true);
        zempo_options.addOption(bool, "store_simulated", false);
        zempo_options.addOption(bool, "keccak_objects", false);
        zempo_options.addOption(bool, "counters", false);
        zempo_options.addOption(bool, "rehearsal_faults", false);
        const zempo_module = b.createModule(.{
            .root_source_file = zempo_root,
            .target = target,
            .optimize = optimize,
        });
        zempo_module.addImport("build_options", zempo_options.createModule());
        const diff_module = b.createModule(.{
            .root_source_file = b.path("tests_zempo.zig"),
            .target = target,
            .optimize = optimize,
        });
        diff_module.addImport("zempo", zempo_module);
        diff_module.addImport("build_options", options.createModule());
        const diff_tests = b.addTest(.{ .root_module = diff_module });
        test_step.dependOn(&b.addRunArtifact(diff_tests).step);
    }
}
