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

/// The calling convention of an `ImplMap` row.
///
/// `ImplMap.attributes` is a `MethodImportAttributes` value. Its calling
/// convention lives in bits 8..10 (`CallingConventionMask`), not in the low
/// bits: bit 0 is `ExactSpelling`, bits 1..2 are the character set, and bit 6
/// is `SetLastError`. Reading the low bits instead therefore reads the
/// character set and mislabels every exported function as cdecl.
///
/// The convention values are the `System.Runtime.InteropServices.CallingConvention`
/// values that `MethodImportAttributes` encodes:
///
/// | Value | Meaning |
/// | --- | --- |
/// | `0x01` | WinApi (platform default) |
/// | `0x02` | Cdecl |
/// | `0x03` | StdCall |
/// | `0x04` | ThisCall |
/// | `0x05` | FastCall |
pub const ImplMapCallconv = enum(u3) {
    winapi = 1,
    cdecl = 2,
    stdcall = 3,
    thiscall = 4,
    fastcall = 5,
};

/// Extract the calling convention from an `ImplMap` attribute word.
pub fn implMapCallconv(attributes: u64) ImplMapCallconv {
    const raw: u3 = @intCast((attributes >> 8) & 0x07);
    return switch (raw) {
        1 => .winapi,
        2 => .cdecl,
        3 => .stdcall,
        4 => .thiscall,
        5 => .fastcall,
        // 0 is not a valid `CallingConvention` value, but it occurs in the
        // wild and means "platform default".
        else => .winapi,
    };
}

pub fn callconvFromImplMap(cc_raw: ImplMapCallconv) []const u8 {
    return switch (cc_raw) {
        .winapi => ".winapi",
        .cdecl => ".c",
        .stdcall => ".winapi",
        .thiscall => x86OnlyCallconv("x86_thiscall"),
        .fastcall => x86OnlyCallconv("x86_fastcall"),
    };
}

/// True when the attribute word names a calling convention the generator
/// supports. Every value in `CallingConventionMask` is supported.
pub fn isSupportedImplMapCallconv(_: ImplMapCallconv) bool {
    return true;
}

pub fn isSupportedUnmanagedCallconv(value: u64) bool {
    return value >= 1 and value <= 5;
}

/// Audited SDK layout facts absent from the pinned metadata's ClassLayout rows.
///
/// The metadata does not carry `DECLSPEC_ALIGN`, so a record the SDK declares
/// with an explicit alignment gets the alignment its fields imply instead.
/// That is an ABI defect, not a cosmetic difference: the SDK allocates and
/// accesses such a record with the declared alignment.
///
/// Every entry here was read out of the Windows SDK headers and confirmed by
/// the exhaustive ABI check (`tools/Test-AbiExhaustive.ps1`), which compares
/// the generated layout against the SDK for every record rather than a
/// curated sample. The list stays closed and namespace-qualified; it is not
/// a general name-based heuristic.
pub fn recordAlignment(ns: []const u8, name: []const u8) ?u32 {
    const entries = [_][3][]const u8{
        // `winnt.h`: DECLSPEC_ALIGN(16) vector and context slots.
        .{ "Windows.Win32.System.Diagnostics.Debug", "M128A", "16" },
        // ARM64_NT_NEON128 is the same 16-byte SDK vector slot. Its metadata
        // union contains a two-double array but omits the SDK's
        // DECLSPEC_ALIGN(16).
        .{ "Windows.Win32.System.Diagnostics.Debug", "ARM64_NT_NEON128", "16" },
        .{ "Windows.Win32.System.Diagnostics.Debug", "XSAVE_FORMAT", "16" },
        // `winnt.h`: an SLIST entry must be 16-byte aligned on Win64, which
        // is why the SDK has a separate type for it and does not use
        // SINGLE_LIST_ENTRY.
        .{ "Windows.Win32.System.Kernel", "SLIST_ENTRY", "16" },
        .{ "Windows.Win32.System.Kernel", "SLIST_HEADER", "16" },
        // `winnt.h`: DECLSPEC_ALIGN(16) on the 64-bit memory information
        // record.
        .{ "Windows.Win32.System.Memory", "MEMORY_BASIC_INFORMATION64", "16" },
    };
    for (entries) |e| {
        if (eql(ns, e[0]) and eql(name, e[1])) return std.fmt.parseInt(u32, e[2], 10) catch unreachable;
    }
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
    try std.testing.expect(isSupportedImplMapCallconv(ImplMapCallconv.thiscall));
    try std.testing.expect(isSupportedImplMapCallconv(ImplMapCallconv.winapi));
}

// The `ImplMap` calling convention is in bits 8..10, not in the low bits.
//
// `MethodImportAttributes` puts `ExactSpelling` in bit 0, the character set
// in bits 1..2 and `SetLastError` in bit 6. Reading the low bits instead
// mislabels every exported function as cdecl.
test "ImplMap calling convention is read from the right bits" {
    // CallingConventionWinApi | CharSetUnicode | ExactSpelling
    try std.testing.expectEqual(ImplMapCallconv.winapi, implMapCallconv(0x0104 | 0x0001));
    // CallingConventionCDecl | CharSetAnsi | ExactSpelling
    try std.testing.expectEqual(ImplMapCallconv.cdecl, implMapCallconv(0x0202 | 0x0001));
    // CallingConventionStdCall | CharSetUnicode
    try std.testing.expectEqual(ImplMapCallconv.stdcall, implMapCallconv(0x0300 | 0x0004));
    // CallingConventionThisCall
    try std.testing.expectEqual(ImplMapCallconv.thiscall, implMapCallconv(0x0400));
    // CallingConventionFastCall
    try std.testing.expectEqual(ImplMapCallconv.fastcall, implMapCallconv(0x0500));
    // SetLastError must not disturb the convention.
    try std.testing.expectEqual(ImplMapCallconv.stdcall, implMapCallconv(0x0300 | 0x0040));
}

// The projected convention has to match what the SDK declares.
test "ImplMap calling convention maps to the right Zig convention" {
    try std.testing.expectEqualStrings(".winapi", callconvFromImplMap(.winapi));
    try std.testing.expectEqualStrings(".c", callconvFromImplMap(.cdecl));
    try std.testing.expectEqualStrings(".winapi", callconvFromImplMap(.stdcall));
    try std.testing.expect(std.mem.indexOf(u8, callconvFromImplMap(.thiscall), ".x86_thiscall") != null);
    try std.testing.expect(std.mem.indexOf(u8, callconvFromImplMap(.fastcall), ".x86_fastcall") != null);
}


