// SPDX-License-Identifier: ISC

const std = @import("std");
const builtin = @import("builtin");

pub fn build(b: *std.Build) void {
    // One exact Zig version keeps generated output byte-for-byte reproducible.
    // Bump lock.json (and fix any std API changes) when moving to a newer Zig.
    const Lock = struct {
        binding_version: []const u8,
        zig_version: []const u8,
        package_minimum_zig_version: []const u8,
        dotnet_sdk_version: ?[]const u8 = null,
        win32metadata_version: []const u8,
        win32metadata_nupkg_sha256: []const u8,
    };
    const parsed = std.json.parseFromSlice(
        Lock,
        std.heap.page_allocator,
        @embedFile("lock.json"),
        .{ .ignore_unknown_fields = false },
    ) catch {
        std.debug.print("invalid lock.json\n", .{});
        @panic("invalid lock.json");
    };
    defer parsed.deinit();
    std.debug.assert(parsed.value.binding_version.len > 0);
    const required = parsed.value.zig_version;
    const v = std.SemanticVersion.parse(required) catch {
        std.debug.print("invalid zig_version in lock.json\n", .{});
        @panic("invalid zig_version in lock.json");
    };
    if (builtin.zig_version.order(v) != .eq) {
        std.debug.print("zig version {s} is required (see lock.json)\n", .{required});
        @panic("unsupported Zig version");
    }
    // The package floor describes compatibility of the generated sources. It
    // may be older than the generator anchor, but never newer than it.
    const floor_text = parsed.value.package_minimum_zig_version;
    const floor = std.SemanticVersion.parse(floor_text) catch {
        std.debug.print("invalid package_minimum_zig_version in lock.json\n", .{});
        @panic("invalid lock.json");
    };
    if (floor.order(v) == .gt) {
        std.debug.print("package_minimum_zig_version {s} is newer than the pinned zig_version {s}\n", .{ floor_text, required });
        @panic("invalid lock.json");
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

    const unit_tests = b.addTest(.{
        .name = "win32zig-unit-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/unit_tests.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const runtime_tests = b.addTest(.{
        .name = "win32-runtime-unit-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("runtime/zig.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_runtime_tests = b.addRunArtifact(runtime_tests);
    const macros_tests = b.addTest(.{
        .name = "win32-macros-unit-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("runtime/macros.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_macros_tests = b.addRunArtifact(macros_tests);
    const unit_step = b.step("unit", "Run source-level Zig unit tests");
    unit_step.dependOn(&run_unit_tests.step);
    unit_step.dependOn(&run_runtime_tests.step);
    unit_step.dependOn(&run_macros_tests.step);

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
