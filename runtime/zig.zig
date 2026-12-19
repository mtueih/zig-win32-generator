// SPDX-License-Identifier: ISC
//! Runtime helpers for the generated Win32 Zig bindings.
//!
//! Hand-maintained (not generated): typed constants for HRESULT/COLORREF and a GUID
//! representation with a compile-time string initializer. Generated binding modules
//! refer to these through the `zig` import alias.
const std = @import("std");

pub const HRESULT = i32;
pub const COLORREF = u32;

pub const Guid = extern struct {
    Data1: u32,
    Data2: u16,
    Data3: u16,
    Data4: [8]u8,

    comptime {
        std.debug.assert(@sizeOf(Guid) == 16);
    }

    /// Parse a `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` GUID string at comptime.
    pub fn initString(comptime str: []const u8) Guid {
        if (str.len != 36) @compileError("GUID must contain exactly 36 characters");
        return comptime blk: {
            if (str[8] != '-' or str[13] != '-' or str[18] != '-' or str[23] != '-')
                @compileError("GUID hyphens must be at offsets 8, 13, 18, and 23");
            var raw: [16]u8 = @splat(0);
            var dst: usize = 0;
            const groups = [_][]const u8{ str[0..8], str[9..13], str[14..18], str[19..23], str[24..36] };
            for (groups) |group| {
                for (group, 0..) |c, i| {
                    const digit = hexVal(c) orelse @compileError("GUID contains a non-hexadecimal character");
                    if (i % 2 == 0) {
                        raw[dst] = @as(u8, digit) << 4;
                    } else {
                        raw[dst] |= digit;
                        dst += 1;
                    }
                }
            }
            if (dst != 16) @compileError("GUID must contain exactly 32 hexadecimal digits");
            break :blk .{
                .Data1 = std.mem.readInt(u32, raw[0..4], .big),
                .Data2 = std.mem.readInt(u16, raw[4..6], .big),
                .Data3 = std.mem.readInt(u16, raw[6..8], .big),
                .Data4 = raw[8..16].*,
            };
        };
    }

    fn hexVal(c: u8) ?u4 {
        if (c >= '0' and c <= '9') return @intCast(c - '0');
        if (c >= 'a' and c <= 'f') return @intCast(c - 'a' + 10);
        if (c >= 'A' and c <= 'F') return @intCast(c - 'A' + 10);
        return null;
    }
};

/// Convert a metadata constant to a Zig value, including integer-to-pointer casts used by
/// string-pointer-typed constants (e.g. MAKEINTRESOURCE-style values).
pub fn typedConst(comptime T: type, comptime value: anytype) T {
    switch (@typeInfo(T)) {
        .pointer => {
            if (value < 0) {
                const v: isize = @intCast(value);
                return @ptrFromInt(@as(usize, @bitCast(v)));
            }
            return @ptrFromInt(@as(usize, @intCast(value)));
        },
        .int => |info| {
            if (value < 0) {
                const Signed = @Int(.signed, info.bits);
                const v: Signed = @intCast(value);
                return @bitCast(v);
            }
            return @intCast(value);
        },
        else => @compileError("typedConst: unsupported target type " ++ @typeName(T)),
    }
}

test {
    const g = Guid.initString("00112233-4455-6677-8899-aabbccddeeff");
    try std.testing.expectEqual(@as(u32, g.Data1), 0x00112233);
    try std.testing.expectEqual(@as(u16, g.Data2), 0x4455);
    try std.testing.expectEqual(@as(u16, g.Data3), 0x6677);
    try std.testing.expectEqual(g.Data4, .{ 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff });
}

test "Guid accepts uppercase and zero GUIDs" {
    const upper = Guid.initString("ABCDEF01-2345-6789-ABCD-EF0123456789");
    try std.testing.expectEqual(@as(u32, 0xABCDEF01), upper.Data1);
    const zero = Guid.initString("00000000-0000-0000-0000-000000000000");
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 0, 0 }, &zero.Data4);
}
