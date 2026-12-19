// SPDX-License-Identifier: ISC
const std = @import("std");

pub const RedirectKind = enum { native, string_u8, string_u16 };

pub const Redirect = struct {
    kind: RedirectKind = .native,
    text: []const u8 = "",
    /// The rendered spelling already includes a leading `?` (Zig optional pointer-like value).
    optional: bool = false,
};

/// Win32 metadata types that projections render as native Zig/std spellings instead of
/// generating a declaration for them.
pub fn redirect(ns: []const u8, name: []const u8) ?Redirect {
    _ = ns;
    // Scalars / typedefs unwrapped to primitives.
    if (eql(name, "BOOL")) return .{ .text = "i32" };
    if (eql(name, "BOOLEAN")) return .{ .text = "u8" };
    if (eql(name, "VARIANT_BOOL")) return .{ .text = "i16" };
    if (eql(name, "CHAR")) return .{ .text = "u8" };
    if (eql(name, "WPARAM")) return .{ .text = "usize" };
    if (eql(name, "LPARAM")) return .{ .text = "isize" };
    if (eql(name, "LRESULT")) return .{ .text = "isize" };
    if (eql(name, "HRESULT")) return .{ .text = "zig.HRESULT" };
    if (eql(name, "COLORREF")) return .{ .text = "zig.COLORREF" };
    if (eql(name, "NTSTATUS")) return .{ .text = "std.os.windows.NTSTATUS" };
    if (eql(name, "GUID") or eql(name, "Guid")) return .{ .text = "zig.Guid" };
    // Pointer-like typedefs.
    if (eql(name, "BSTR")) return .{ .text = "*u16", .optional = true };
    if (eql(name, "PSTR")) return .{ .kind = .string_u8 };
    if (eql(name, "PWSTR")) return .{ .kind = .string_u16 };
    // Handles that are better represented by the standard library types.
    if (eql(name, "HANDLE")) return .{ .text = "std.os.windows.HANDLE", .optional = true };
    if (eql(name, "HINSTANCE")) return .{ .text = "std.os.windows.HINSTANCE", .optional = true };
    return null;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Known type-name collisions: original metadata name -> replacement Zig identifier.
pub fn typeRename(orig: []const u8) []const u8 {
    const entries = [_][2][]const u8{
        .{ "VK_F", "VK_F_TABLE" },
    };
    for (entries) |e| if (eql(orig, e[0])) return e[1];
    return orig;
}

/// CallingConvention values from System.Runtime.InteropServices.CallingConvention.
/// Zig 0.17.1 supports x86_thiscall/x86_fastcall on x86. On x64/ARM64
/// Windows these legacy distinctions collapse to the platform ABI. Never
/// silently turn an x86 thiscall/fastcall into stdcall.
pub fn callconvFromUnmanagedAttr(value: u64) []const u8 {
    return switch (value) {
        2 => ".c", // Cdecl
        4 => x86OnlyCallconv("x86_thiscall"),
        5 => x86OnlyCallconv("x86_fastcall"),
        1, 3 => ".winapi", // Winapi / StdCall
        else => unsupportedCallconv(),
    };
}

pub fn callconvFromImplMap(cc_raw: u3) []const u8 {
    return switch (cc_raw) {
        0 => ".winapi", // IMAGE_SYM_ABSOLUTE / platform default (winapi)
        1 => ".c", // cdecl
        2, 3 => ".winapi", // stdcall / platform default
        4 => x86OnlyCallconv("x86_thiscall"),
        5 => x86OnlyCallconv("x86_fastcall"),
        else => unsupportedCallconv(),
    };
}

pub fn isSupportedImplMapCallconv(cc_raw: u3) bool {
    return cc_raw <= 5; // 0=winapi, 1=cdecl, 2=stdcall, 3=thiscall, 4=fastcall, 5=varargs
}

pub fn isSupportedUnmanagedCallconv(value: u64) bool {
    return value >= 1 and value <= 5;
}

/// Audited SDK layout facts absent from the pinned metadata's ClassLayout rows.
/// M128A is DECLSPEC_ALIGN(16) in winnt.h for both x86 and x64. Keep this
/// closed list namespace-qualified; it is not a general name-based heuristic.
pub fn recordAlignment(ns: []const u8, name: []const u8) ?u32 {
    if (eql(ns, "Windows.Win32.System.Diagnostics.Debug") and eql(name, "M128A")) return 16;
    // ARM64_NT_NEON128 is the same 16-byte SDK vector slot. Its metadata union
    // contains a two-double array but omits the SDK's DECLSPEC_ALIGN(16).
    if (eql(ns, "Windows.Win32.System.Diagnostics.Debug") and eql(name, "ARM64_NT_NEON128")) return 16;
    return null;
}

/// Map the IR MethodSig, including its explicit calling-convention identity.
pub fn callconvFromMethodSig(sig: *const @import("ir.zig").MethodSig) []const u8 {
    if (sig.vararg()) return ".c";
    const name = sig.calling_convention_name;
    if (std.mem.eql(u8, name, "ThisCall")) return x86OnlyCallconv("x86_thiscall");
    if (std.mem.eql(u8, name, "FastCall")) return x86OnlyCallconv("x86_fastcall");
    if (std.mem.eql(u8, name, "C") or std.mem.eql(u8, name, "Cdecl")) return ".c";
    if (std.mem.eql(u8, name, "StdCall") or std.mem.eql(u8, name, "Winapi") or
        std.mem.eql(u8, name, "Default") or std.mem.eql(u8, name, "Unmanaged")) return ".winapi";
    return switch (sig.calling_convention & 0x0f) {
        0x01, 0x02, 0x03, 0x04 => ".winapi",
        0x05 => ".c",
        else => unsupportedCallconv(),
    };
}

fn x86OnlyCallconv(comptime tag: []const u8) []const u8 {
    return "switch (builtin.target.cpu.arch) { .x86 => .{ ." ++ tag ++ " = .{} }, .x86_64, .aarch64 => .winapi, else => @compileError(\"unsupported Windows calling-convention target\") }";
}

fn unsupportedCallconv() []const u8 {
    return "@compileError(\"unsupported calling convention\")";
}

/// Explicit, audited projections for external WinRT types that are not emitted
/// by this package. This is intentionally a closed list: any other unresolved
/// named type is a generation error.
pub fn externalProjection(ns: []const u8, name: []const u8) bool {
    const entries = [_][2][]const u8{
        .{ "Windows.System", "DispatcherQueueController" },
        .{ "Windows.UI.Composition", "ICompositionSurface" },
        .{ "Windows.UI.Composition", "CompositionGraphicsDevice" },
        .{ "Windows.UI.Composition", "CompositionTexture" },
        .{ "Windows.UI.Composition", "CompositionCapabilities" },
        .{ "Windows.UI.Composition.Desktop", "DesktopWindowTarget" },
        .{ "Windows.Foundation", "IPropertyValue" },
        .{ "Windows.Graphics.Effects", "IGraphicsEffectSource" },
        .{ "Windows.Foundation.Collections", "IPropertySet" },
        .{ "Windows.Storage.Streams", "IPropertySetSerializer" },
    };
    for (entries) |e| {
        if (std.mem.eql(u8, ns, e[0]) and std.mem.eql(u8, name, e[1])) return true;
    }
    return false;
}

test "external projection is closed" {
    try std.testing.expect(externalProjection("Windows.Foundation", "IPropertyValue"));
    try std.testing.expect(!externalProjection("Windows.Foundation", "IUnknown"));
    try std.testing.expect(!externalProjection("Windows.Win32.Foundation", "IPropertyValue"));
}

test "calling convention mapping preserves x86 thiscall and fastcall" {
    const ir = @import("ir.zig");
    const void_type = ir.prim(.void_);
    var sig: ir.MethodSig = .{
        .header = 0x23,
        .calling_convention = 3,
        .calling_convention_name = "ThisCall",
        .attributes = 0,
        .generic = false,
        .instance = true,
        .explicit_this = false,
        .generic_parameter_count = 0,
        .required_parameter_count = 0,
        .return_type = @constCast(&void_type),
        .parameter_types = &.{},
    };
    try std.testing.expect(std.mem.indexOf(u8, callconvFromMethodSig(&sig), ".x86_thiscall") != null);
    sig.calling_convention_name = "FastCall";
    try std.testing.expect(std.mem.indexOf(u8, callconvFromMethodSig(&sig), ".x86_fastcall") != null);
    sig.calling_convention_name = "C";
    try std.testing.expectEqualStrings(".c", callconvFromMethodSig(&sig));
    sig.calling_convention = 5;
    sig.calling_convention_name = "VarArgs";
    try std.testing.expectEqualStrings(".c", callconvFromMethodSig(&sig));
    try std.testing.expect(isSupportedImplMapCallconv(4));
    try std.testing.expect(isSupportedImplMapCallconv(0)); // winapi/platform default
    try std.testing.expect(!isSupportedImplMapCallconv(6)); // field/reserved
    try std.testing.expect(!isSupportedImplMapCallconv(7)); // local/reserved
}
