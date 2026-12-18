// SPDX-License-Identifier: ISC
const std = @import("std");

pub fn build(b: *std.Build) void {
    _ = b.addModule("{{NAME}}", .{
        .root_source_file = b.path("src/root.zig"),
    });
}
