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
        var raw: [16]u8 = undefined;
        var dst: usize = 0;
        var i: usize = 0;
        while (i < str.len and dst < 16) : (i += 1) {
            if (str[i] == '-') continue;
            const hi = hexVal(str[i]);
            const lo = hexVal(str[i + 1]);
            raw[dst] = (@as(u8, hi) << 4) | lo;
            dst += 1;
            i += 1;
        }
        return .{
            .Data1 = std.mem.readInt(u32, raw[0..4], .big),
            .Data2 = std.mem.readInt(u16, raw[4..6], .big),
            .Data3 = std.mem.readInt(u16, raw[6..8], .big),
            .Data4 = raw[8..16].*,
        };
    }

    fn hexVal(c: u8) u4 {
        if (c >= '0' and c <= '9') return @intCast(c - '0');
        if (c >= 'a' and c <= 'f') return @intCast(c - 'a' + 10);
        if (c >= 'A' and c <= 'F') return @intCast(c - 'A' + 10);
        @panic("invalid hex");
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
                const U = std.meta.Int(.unsigned, info.bits);
                const mask: u128 = (@as(u128, 1) << @intCast(info.bits)) - 1;
                const v128: i128 = value;
                return @bitCast(@as(U, @intCast(@as(u128, @bitCast(v128)) & mask)));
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
