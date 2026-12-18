// SPDX-License-Identifier: ISC
const std = @import("std");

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
pub fn ident(arena: std.mem.Allocator, name: []const u8) []const u8 {
    if (isPlainIdent(name) and !isKeyword(name)) return name;
    return std.fmt.allocPrint(arena, "@\"{s}\"", .{name}) catch @panic("oom");
}

/// Namespace segment / file name conversion: insert `_` before an uppercase letter that
/// follows a lowercase letter, then lowercase everything.
///   UI -> ui, Direct3D -> direct3d, MsXml -> ms_xml, WinML -> win_ml, AllJoyn -> all_joyn
pub fn snake(arena: std.mem.Allocator, name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name, 0..) |c, i| {
        if (i > 0 and std.ascii.isUpper(c) and std.ascii.isLower(name[i - 1])) {
            out.append(arena, '_') catch @panic("oom");
        }
        out.append(arena, std.ascii.toLower(c)) catch @panic("oom");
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
        segs.append(arena, snake(arena, seg)) catch @panic("oom");
        alias.appendSlice(arena, seg) catch @panic("oom");
    }
    var path: std.ArrayList(u8) = .empty;
    path.appendSlice(arena, "src/win32") catch @panic("oom");
    for (segs.items) |s| {
        path.append(arena, '/') catch @panic("oom");
        path.appendSlice(arena, s) catch @panic("oom");
    }
    path.appendSlice(arena, ".zig") catch @panic("oom");
    return .{ .rel = rel, .segs = segs.items, .file_path = path.items, .alias = alias.items };
}

/// Compute a relative import path from one file (given as "/"-separated path) to another.
pub fn relativeImport(arena: std.mem.Allocator, from_file: []const u8, to_file: []const u8) []const u8 {
    var from_dirs: std.ArrayList([]const u8) = .empty;
    var fit = std.mem.splitScalar(u8, from_file, '/');
    var from_parts: std.ArrayList([]const u8) = .empty;
    while (fit.next()) |d| from_parts.append(arena, d) catch @panic("oom");
    for (from_parts.items[0 .. from_parts.items.len - 1]) |d| from_dirs.append(arena, d) catch @panic("oom");
    var to_parts: std.ArrayList([]const u8) = .empty;
    var tit = std.mem.splitScalar(u8, to_file, '/');
    while (tit.next()) |p| to_parts.append(arena, p) catch @panic("oom");

    var common: usize = 0;
    while (common < from_dirs.items.len and common + 1 < to_parts.items.len and
        std.mem.eql(u8, from_dirs.items[common], to_parts.items[common])) : (common += 1)
    {}

    var out: std.ArrayList(u8) = .empty;
    var up = from_dirs.items.len - common;
    while (up > 0) : (up -= 1) out.appendSlice(arena, "../") catch @panic("oom");
    for (to_parts.items[common..], 0..) |p, i| {
        if (i > 0) out.append(arena, '/') catch @panic("oom");
        out.appendSlice(arena, p) catch @panic("oom");
    }
    return out.items;
}
