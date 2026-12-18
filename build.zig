// SPDX-License-Identifier: ISC
const std = @import("std");
const builtin = @import("builtin");

pub fn build(b: *std.Build) void {
    // One exact Zig version keeps generated output byte-for-byte reproducible.
    // Bump versions.json (and fix any std API changes) when moving to a newer Zig.
    const Versions = struct {
        zig: []const u8,
        win32metadata: struct {
            version: []const u8,
            nupkgSha256: []const u8,
        },
    };
    const parsed = std.json.parseFromSlice(
        Versions,
        std.heap.page_allocator,
        @embedFile("versions.json"),
        .{ .ignore_unknown_fields = false },
    ) catch {
        std.debug.print("invalid versions.json\n", .{});
        @panic("invalid versions.json");
    };
    defer parsed.deinit();
    const required = parsed.value.zig;
    const v = std.SemanticVersion.parse(required) catch {
        std.debug.print("invalid zig version in versions.json\n", .{});
        @panic("invalid zig version in versions.json");
    };
    if (builtin.zig_version.order(v) != .eq) {
        std.debug.print("zig version {s} is required (see versions.json)\n", .{required});
        @panic("unsupported Zig version");
    }
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "win32zig",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(exe);

    const build_step = b.step("build", "Build the win32zig generator");
    build_step.dependOn(b.getInstallStep());

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    const run_step = b.step("run", "Generate a Zig library from strict WinMD IR");
    run_step.dependOn(&run.step);

    // zig build gen -- --ir <dir> --out <dir> [reports]
    const gen = b.addRunArtifact(exe);
    gen.addPassthruArgs();
    const gen_step = b.step("gen", "Generate Zig bindings from WinMD IR");
    gen_step.dependOn(&gen.step);

    // All verification is self-contained: Invoke-Tests.ps1 runs the full pipeline into
    // the git-ignored zig-out directory, then checks that temporary output. No other repo.
    const check = b.addSystemCommand(&.{ "pwsh", "-NoProfile", "-File", "tools/Invoke-Tests.ps1" });
    const check_step = b.step("check", "Generate locally and compile-check every namespace module");
    check_step.dependOn(&check.step);

    const test_cmd = b.addSystemCommand(&.{ "pwsh", "-NoProfile", "-File", "tools/Invoke-Tests.ps1", "-Quick" });
    const test_step = b.step("test", "Generate locally and run ABI/runtime smoke tests");
    test_step.dependOn(&test_cmd.step);

    const verify_cmd = b.addSystemCommand(&.{ "pwsh", "-NoProfile", "-File", "tools/Invoke-Tests.ps1", "-Determinism" });
    const verify_step = b.step("verify", "Full self-contained verification including determinism");
    verify_step.dependOn(&verify_cmd.step);

}
