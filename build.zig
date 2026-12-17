// SPDX-License-Identifier: ISC
const std = @import("std");
const builtin = @import("builtin");

comptime {
    // One exact Zig version keeps generated output byte-for-byte reproducible.
    // Bump zig-version.txt (and fix any std API changes) when moving to a newer Zig.
    const required = std.mem.trim(u8, @embedFile("zig-version.txt"), " \r\n\t");
    const v = std.SemanticVersion.parse(required) catch unreachable;
    if (builtin.zig_version.order(v) != .eq) @compileError(
        "zig version " ++ required ++ " is required (see zig-version.txt)",
    );
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // In-house ECMA-335 reader; no third-party parser dependency.
    const winmd_mod = b.addModule("winmd", .{
        .root_source_file = b.path("src/winmd.zig"),
    });

    const exe = b.addExecutable(.{
        .name = "win32zig",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "winmd", .module = winmd_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    const run_step = b.step("run", "Run the win32zig generator");
    run_step.dependOn(&run.step);

    // zig build gen -- <winmd> --out <dir>
    const gen = b.addRunArtifact(exe);
    gen.addPassthruArgs();
    const gen_step = b.step("gen", "Generate Zig bindings from a winmd file");
    gen_step.dependOn(&gen.step);

    // All verification is self-contained: run_tests.py generates into the git-ignored
    // zig-out/win32 directory first, then checks that temporary output. No other repo.
    const check = b.addSystemCommand(&.{ "python", "tools/run_tests.py" });
    const check_step = b.step("check", "Generate locally and compile-check every namespace module");
    check_step.dependOn(&check.step);

    const test_cmd = b.addSystemCommand(&.{ "python", "tools/run_tests.py", "--quick" });
    const test_step = b.step("test", "Generate locally and run ABI/runtime smoke tests");
    test_step.dependOn(&test_cmd.step);

    const verify_cmd = b.addSystemCommand(&.{ "python", "tools/run_tests.py", "--determinism" });
    const verify_step = b.step("verify", "Full self-contained verification including determinism");
    verify_step.dependOn(&verify_cmd.step);

    const fetch_meta = b.addSystemCommand(&.{ "python", "tools/win32metadata.py", "fetch" });
    const fetch_meta_step = b.step("fetch-metadata", "Fetch the pinned win32metadata release");
    fetch_meta_step.dependOn(&fetch_meta.step);

    const check_meta = b.addSystemCommand(&.{ "python", "tools/win32metadata.py", "check" });
    const check_meta_step = b.step("check-metadata", "Check GitHub for a newer win32metadata release");
    check_meta_step.dependOn(&check_meta.step);
}
