// SPDX-License-Identifier: ISC
//! Builds the example against the generated package.
//!
//! Run it from the repository root after the pipeline has produced a package:
//!
//! ```text
//! zig build --build-file examples/build.zig example
//! ```
//!
//! The example is compiled, not run: the verification suite checks that a
//! consumer can build against the bindings, and running it would depend on a
//! console being attached.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const package_dir = b.option([]const u8, "package-dir",
        "Path to the generated package (default: ../zig-out/package)") orelse "../zig-out/package";

    const example = b.addExecutable(.{
        .name = "win32-example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("hello_world.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    // The example imports the package by name, exactly as a dependent
    // project does. An absolute package path is resolved against the current
    // directory, because a build file's paths are relative to its own root.
    const root_path = if (std.fs.path.isAbsolute(package_dir))
        b.graph.cwdRelativePath(b.fmt("{s}/src/root.zig", .{package_dir}))
    else
        b.path(b.fmt("{s}/src/root.zig", .{package_dir}));
    example.root_module.addAnonymousImport("win32", .{
        .root_source_file = root_path,
    });

    const run = b.addRunArtifact(example);
    const step = b.step("example", "Build the example consumer");
    step.dependOn(&run.step);
}
