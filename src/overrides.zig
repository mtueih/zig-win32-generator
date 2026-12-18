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

/// Calling convention enum from System.Runtime.InteropServices.CallingConvention.
pub fn callconvFromUnmanagedAttr(value: u64) []const u8 {
    return switch (value) {
        2 => ".c", // Cdecl
        4, 5 => ".winapi", // ThisCall / FastCall: not representable directly, fall back
        else => ".winapi", // Winapi / StdCall
    };
}

pub fn callconvFromImplMap(cc_raw: u3) []const u8 {
    return switch (cc_raw) {
        1 => ".c", // cdecl
        else => ".winapi", // platform_api / stdcall / thiscall / fastcall
    };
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
