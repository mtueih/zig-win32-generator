// SPDX-License-Identifier: ISC
const std = @import("std");
const oom = @import("oom.zig");

/// Zig keywords + primitive type names that must be escaped when used as identifiers.
const keywords = [_][]const u8{
    "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async", "await",
    "break",   "callconv", "catch",  "comptime", "const",  "continue", "defer", "else", "enum",
    "errdefer", "error",  "export",  "extern", "fn",     "for",      "if",    "inline",
    "linksection", "noalias", "noinline", "nosuspend", "opaque", "or", "orelse", "packed",
    "pub",     "resume", "return",   "struct", "suspend", "switch",  "test",  "threadlocal",
    "try",     "union",  "unreachable", "usingnamespace", "var", "void", "volatile", "while",
    // primitive types / values that would shadow or fail as field names
    "anyerror", "anyopaque", "bool", "c_char", "c_short", "c_ushort", "c_int", "c_uint", "c_long",
    "c_ulong", "c_longlong", "c_ulonglong", "c_longdouble", "c_void", "f16", "f32", "f64", "f80",
    "f128", "i1", "i2", "i4", "i8", "i16", "i32", "i64", "i128", "isize", "u1", "u2", "u4", "u8",
    "u16", "u32", "u64", "u128", "usize",
    "noreturn", "type", "true", "false", "null", "undefined", "comptime_int", "comptime_float",
    "i128", "u128",
};

pub fn isKeyword(name: []const u8) bool {
    for (keywords) |k| if (std.mem.eql(u8, k, name)) return true;
    return false;
}

pub fn isPlainIdent(name: []const u8) bool {
    if (name.len == 0) return false;
    const c0 = name[0];
    if (!(std.ascii.isAlphabetic(c0) or c0 == '_')) return false;
    for (name[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

/// Render an identifier for use in a declaration position, escaping with `@"..."` when needed.
///
/// A quoted identifier is a string literal, so the name has to be escaped
/// like one. The metadata loader does not restrict identifier bytes, so a
/// name containing a quote or a backslash would otherwise produce a
/// declaration that does not compile.
pub fn ident(arena: std.mem.Allocator, name: []const u8) []const u8 {
    if (isPlainIdent(name) and !isKeyword(name)) return name;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "@\"") catch oom.fail();
    for (name) |c| switch (c) {
        '"' => out.appendSlice(arena, "\\\"") catch oom.fail(),
        '\\' => out.appendSlice(arena, "\\\\") catch oom.fail(),
        '\n' => out.appendSlice(arena, "\\n") catch oom.fail(),
        '\r' => out.appendSlice(arena, "\\r") catch oom.fail(),
        '\t' => out.appendSlice(arena, "\\t") catch oom.fail(),
        else => if (c < 0x20 or c == 0x7f) {
            out.print(arena, "\\x{x:0>2}", .{c}) catch oom.fail();
        } else {
            out.append(arena, c) catch oom.fail();
        },
    };
    out.append(arena, '"') catch oom.fail();
    return out.items;
}

test "a plain identifier is left alone" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("CreateFileW", ident(arena, "CreateFileW"));
    try std.testing.expectEqualStrings("_private", ident(arena, "_private"));
}

test "a keyword is escaped" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("@\"struct\"", ident(arena, "struct"));
    try std.testing.expectEqualStrings("@\"type\"", ident(arena, "type"));
}

// The metadata loader does not restrict identifier bytes, so a name with a
// quote or a backslash has to be escaped. An unescaped name produces a
// declaration that does not compile.
test "an identifier with a quote or a backslash is escaped" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("@\"a\\\"b\"", ident(arena, "a\"b"));
    try std.testing.expectEqualStrings("@\"a\\\\b\"", ident(arena, "a\\b"));
    try std.testing.expectEqualStrings("@\"a\\nb\"", ident(arena, "a\nb"));
    try std.testing.expectEqualStrings("@\"a\\x01b\"", ident(arena, "a\x01b"));
}

/// Namespace segment / file name conversion: insert `_` before an uppercase letter that
/// follows a lowercase letter, then lowercase everything.
///   UI -> ui, Direct3D -> direct3d, MsXml -> ms_xml, WinML -> win_ml, AllJoyn -> all_joyn
pub fn snake(arena: std.mem.Allocator, name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name, 0..) |c, i| {
        if (i > 0 and std.ascii.isUpper(c) and std.ascii.isLower(name[i - 1])) {
            out.append(arena, '_') catch oom.fail();
        }
        out.append(arena, std.ascii.toLower(c)) catch oom.fail();
    }
    return out.items;
}

pub const NamespacePath = struct {
    /// Original dotted path after the "Windows.Win32." prefix, e.g. "UI.WindowsAndMessaging".
    rel: []const u8,
    /// snake_case segments, e.g. ["ui", "windows_and_messaging"].
    segs: []const []const u8,
    /// Path relative to the library root, e.g. "src/win32/ui/windows_and_messaging.zig".
    file_path: []const u8,
    /// Import alias-style CamelCase of original segments, e.g. "SystemDiagnosticsDebug".
    alias: []const u8,
};

pub const win32_prefix = "Windows.Win32.";

/// Split a namespace full name into its path pieces.
pub fn namespacePath(arena: std.mem.Allocator, full: []const u8) NamespacePath {
    const rel = if (std.mem.startsWith(u8, full, win32_prefix)) full[win32_prefix.len..] else full;
    var segs: std.ArrayList([]const u8) = .empty;
    var alias: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, rel, '.');
    while (it.next()) |seg| {
        if (seg.len == 0) continue;
        segs.append(arena, snake(arena, seg)) catch oom.fail();
        alias.appendSlice(arena, seg) catch oom.fail();
    }
    var path: std.ArrayList(u8) = .empty;
    path.appendSlice(arena, "src/win32") catch oom.fail();
    for (segs.items) |s| {
        path.append(arena, '/') catch oom.fail();
        path.appendSlice(arena, s) catch oom.fail();
    }
    path.appendSlice(arena, ".zig") catch oom.fail();
    return .{ .rel = rel, .segs = segs.items, .file_path = path.items, .alias = alias.items };
}

/// Compute a relative import path from one file (given as "/"-separated path) to another.
pub fn relativeImport(arena: std.mem.Allocator, from_file: []const u8, to_file: []const u8) []const u8 {
    var from_dirs: std.ArrayList([]const u8) = .empty;
    var fit = std.mem.splitScalar(u8, from_file, '/');
    var from_parts: std.ArrayList([]const u8) = .empty;
    while (fit.next()) |d| from_parts.append(arena, d) catch oom.fail();
    for (from_parts.items[0 .. from_parts.items.len - 1]) |d| from_dirs.append(arena, d) catch oom.fail();
    var to_parts: std.ArrayList([]const u8) = .empty;
    var tit = std.mem.splitScalar(u8, to_file, '/');
    while (tit.next()) |p| to_parts.append(arena, p) catch oom.fail();

    var common: usize = 0;
    while (common < from_dirs.items.len and common + 1 < to_parts.items.len and
        std.mem.eql(u8, from_dirs.items[common], to_parts.items[common])) : (common += 1)
    {}

    var out: std.ArrayList(u8) = .empty;
    var up = from_dirs.items.len - common;
    while (up > 0) : (up -= 1) out.appendSlice(arena, "../") catch oom.fail();
    for (to_parts.items[common..], 0..) |p, i| {
        if (i > 0) out.append(arena, '/') catch oom.fail();
        out.appendSlice(arena, p) catch oom.fail();
    }
    return out.items;
}
