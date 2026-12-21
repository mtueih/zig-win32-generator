// SPDX-License-Identifier: ISC
const std = @import("std");

pub fn build(b: *std.Build) void {
    _ = b.addModule("{{NAME}}", .{
        .root_source_file = b.path("src/root.zig"),
    });

    // Zig version policy: the package requires a compiler no older than
    // `minimum_zig_version`, and nothing stricter. The anchor — the exact
    // compiler the bindings were generated and verified with — is provenance
    // recorded in win32-manifest.json, not a build constraint: the comptime
    // layout assertions in src/ re-verify the ABI on whichever compiler
    // builds the tree. The floor rises only when a Zig release changes what
    // the generated sources can parse (syntax), never merely because the
    // anchor moved to a newer compatible release.
    const generated = readGeneratedZigVersion(b.allocator) catch |err| switch (err) {
        error.UnreadableManifest => {
            std.debug.print(
                "{{NAME}} package: win32-manifest.json cannot be read; the package cannot be built\n",
                .{},
            );
            std.process.exit(1);
        },
        error.MissingZigVersion => {
            std.debug.print(
                "{{NAME}} package: win32-manifest.json does not record a Zig version\n",
                .{},
            );
            std.process.exit(1);
        },
    };

    const actual = builtin.zig_version;
    const minimum = std.SemanticVersion.parse(minimum_zig_version) catch unreachable;
    if (actual.order(minimum) == .lt) {
        std.debug.print(
            "{{NAME}} package: this package requires Zig " ++ minimum_zig_version ++
                " or newer, but Zig {f} is running\n",
            .{actual},
        );
        std.process.exit(1);
    }
    if (actual.order(generated) != .eq) {
        std.debug.print(
            "{{NAME}} package: note: bindings generated and verified with Zig {f}; " ++
                "Zig {f} is running, and the comptime layout assertions re-verify the ABI\n",
            .{ generated, actual },
        );
    }
}

const minimum_zig_version = "{{MINIMUM_ZIG_VERSION}}";
const builtin = @import("builtin");

const ManifestError = error{
    UnreadableManifest,
    MissingZigVersion,
};

/// Read the Zig version the package was generated with (the anchor).
///
/// The manifest already records it, so the package needs no extra file to
/// state its provenance. It is embedded at build time, so the note cannot be
/// defeated by editing a file next to the package.
fn readGeneratedZigVersion(allocator: std.mem.Allocator) ManifestError!std.SemanticVersion {
    const bytes = @embedFile("win32-manifest.json");

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{}) catch
        return error.UnreadableManifest;
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |o| o,
        else => return error.UnreadableManifest,
    };
    const zig_version = root.get("zigVersion") orelse return error.MissingZigVersion;
    const text = switch (zig_version) {
        .string => |s| s,
        else => return error.MissingZigVersion,
    };

    return std.SemanticVersion.parse(text) catch return error.MissingZigVersion;
}
