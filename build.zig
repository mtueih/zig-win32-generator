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

    const install_meta = b.addSystemCommand(&.{ "pwsh", "-NoProfile", "-File", "tools/win32-sdk-metadata.ps1", "install" });
    const install_meta_step = b.step("install-metadata", "Install the pinned Windows SDK Win32 metadata");
    install_meta_step.dependOn(&install_meta.step);

    const check_meta_update = b.addSystemCommand(&.{ "pwsh", "-NoProfile", "-File", "tools/win32-sdk-metadata.ps1", "check-update" });
    const check_meta_update_step = b.step("check-metadata-update", "Check GitHub for a newer Windows SDK Win32 metadata release");
    check_meta_update_step.dependOn(&check_meta_update.step);
}
