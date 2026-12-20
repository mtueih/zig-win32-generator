// SPDX-License-Identifier: ISC
//! Win32 built-in helpers that the metadata cannot express.
//!
//! The Windows SDK expresses a large part of its everyday vocabulary as C
//! macros: `SUCCEEDED`, `FAILED`, `MAKEINTRESOURCE`, `FIELD_OFFSET`,
//! `LOWORD`, `HIWORD`, and the `*_S_OK` / `*_ERR` families. A macro has no
//! metadata representation at all, so a projection of `win32metadata` cannot
//! produce one. Without these helpers a caller has to re-derive them at every
//! use site, which is exactly the kind of boilerplate a binding exists to
//! remove.
//!
//! Everything here is `comptime`-friendly, dependency-free and free of
//! Windows headers, so it can be used from the generated package, from the
//! generator's own tests, and from any host that links the package. The
//! spellings follow the SDK exactly, so a line of Zig reads like the
//! corresponding line of C.
//!
//! This module is hand-written, not generated. It is copied into the package
//! next to `zig.zig`.

const std = @import("std");

/// The Win32 `HRESULT` type: a signed 32-bit status code.
pub const HRESULT = i32;
/// The Win32 `COLORREF` type: a `0x00BBGGRR` colour value.
pub const COLORREF = u32;

/// True when `hr` is a success code.
///
/// The SDK defines this as `hr >= 0`, which covers both `S_OK` and
/// `S_FALSE`. `S_FALSE` is a success code that means "no more items", so
/// treating it as a failure is a common bug; this helper matches the SDK.
pub inline fn SUCCEEDED(hr: HRESULT) bool {
    return hr >= 0;
}

/// True when `hr` is a failure code.
pub inline fn FAILED(hr: HRESULT) bool {
    return hr < 0;
}

/// The `S_OK` success code.
pub const S_OK: HRESULT = 0;
/// The `S_FALSE` success code: "no more items".
pub const S_FALSE: HRESULT = 1;
/// The `E_FAIL` failure code.
pub const E_FAIL: HRESULT = @bitCast(@as(u32, 0x80004005));
/// The `E_INVALIDARG` failure code.
pub const E_INVALIDARG: HRESULT = @bitCast(@as(u32, 0x80070057));
/// The `E_OUTOFMEMORY` failure code.
pub const E_OUTOFMEMORY: HRESULT = @bitCast(@as(u32, 0x8007000E));
/// The `E_NOTIMPL` failure code.
pub const E_NOTIMPL: HRESULT = @bitCast(@as(u32, 0x80004001));
/// The `E_ACCESSDENIED` failure code.
pub const E_ACCESSDENIED: HRESULT = @bitCast(@as(u32, 0x80070005));
/// The `E_HANDLE` failure code.
pub const E_HANDLE: HRESULT = @bitCast(@as(u32, 0x80070006));
/// The `E_NOINTERFACE` failure code.
pub const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x80004002));

/// Convert a Win32 error code into the `HRESULT` that a COM API returns for it.
///
/// The SDK's `HRESULT_FROM_WIN32` is
/// `((HRESULT)(x) <= 0 ? (HRESULT)(x) : (HRESULT)((x & 0x0000FFFF) | (FACILITY_WIN32 << 16) | 0x80000000))`.
///
/// The comparison is made *after* the cast to `HRESULT`, so a code whose high
/// bit is set is already an `HRESULT` and is returned unchanged.
/// `HRESULT_FROM_WIN32(0)` is therefore `S_OK`, and
/// `HRESULT_FROM_WIN32(0x80000005)` is the failure code it already is.
pub inline fn HRESULT_FROM_WIN32(err: u32) HRESULT {
    const as_hresult: i32 = @bitCast(err);
    if (as_hresult <= 0) return as_hresult;
    // The SDK masks the code down to 16 bits, so a larger value wraps into the
    // low bits rather than being rejected.
    return @bitCast(@as(u32, 0x80070000) | (err & 0xffff));
}

/// The `HRESULT` that corresponds to a Win32 error code.
pub inline fn WIN32_FROM_HRESULT(hr: HRESULT) u32 {
    if (FAILED(hr)) {
        const code = @as(u32, @bitCast(hr)) & 0xffff;
        if (code != 0 and (@as(u32, @bitCast(hr)) & 0xffff0000) == 0x80070000) {
            return code;
        }
    }
    return 0;
}

/// The low 16 bits of a 32-bit value.
pub inline fn LOWORD(value: u32) u16 {
    return @truncate(value);
}

/// The high 16 bits of a 32-bit value.
pub inline fn HIWORD(value: u32) u16 {
    return @truncate(value >> 16);
}

/// The low byte of a 16-bit value.
pub inline fn LOBYTE(value: u16) u8 {
    return @truncate(value);
}

/// The high byte of a 16-bit value.
pub inline fn HIBYTE(value: u16) u8 {
    return @truncate(value >> 8);
}

/// The signed 16-bit value of a 32-bit value.
pub inline fn SWORD(value: u32) i16 {
    return @bitCast(LOWORD(value));
}

/// The byte offset of a field inside a record.
///
/// The SDK's `FIELD_OFFSET` is `offsetof`, which is exactly what this
/// computes. The type must be a struct or a union, matching `offsetof`'s own
/// requirement.
pub inline fn FIELD_OFFSET(comptime T: type, comptime field: []const u8) usize {
    return @offsetOf(T, field);
}

/// The size of a record, in bytes.
pub inline fn SIZEOF(comptime T: type) usize {
    return @sizeOf(T);
}

/// A string resource identifier, as the SDK's `MAKEINTRESOURCE` produces it.
///
/// The SDK turns an integer id into a pointer whose value is the id itself.
/// The result is a sentinel-terminated wide string pointer only in the sense
/// that the API never dereferences it; it is compared, never read. The type
/// therefore has to be a pointer to a wide character, and the value is the
/// integer, not an address.
pub inline fn MAKEINTRESOURCE(id: u16) [*:0]const u16 {
    return @ptrFromInt(id);
}

/// `GetLastError` reports this when a handle is not a valid handle.
pub const INVALID_HANDLE_VALUE: std.os.windows.HANDLE = @ptrFromInt(std.math.maxInt(usize));

/// `INVALID_HANDLE_VALUE` as the SDK spells it: a handle, not a pointer.
pub const INVALID_HANDLE_VALUE_PTR: ?*anyopaque = @ptrFromInt(std.math.maxInt(usize));

test "SUCCEEDED and FAILED follow the SDK definition" {
    try std.testing.expect(SUCCEEDED(S_OK));
    try std.testing.expect(SUCCEEDED(S_FALSE));
    try std.testing.expect(!FAILED(S_OK));
    try std.testing.expect(FAILED(E_FAIL));
    try std.testing.expect(!SUCCEEDED(E_FAIL));
    try std.testing.expect(FAILED(E_INVALIDARG));
}

test "HRESULT_FROM_WIN32 matches the SDK mapping" {
    // The SDK maps a positive code onto 0x80070000 | (code & 0xffff) and
    // returns a non-positive code unchanged.
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0x80070005))), HRESULT_FROM_WIN32(5));
    try std.testing.expectEqual(S_OK, HRESULT_FROM_WIN32(0));
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0x80070000))), HRESULT_FROM_WIN32(0x10000));
    // The SDK masks the code to 16 bits, so 0x8000 keeps its low bits.
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0x80078000))), HRESULT_FROM_WIN32(0x8000));
    // The comparison happens after the cast to HRESULT, so a code whose high
    // bit is set is already an HRESULT and is returned unchanged.
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0x80000005))), HRESULT_FROM_WIN32(0x80000005));
    try std.testing.expectEqual(@as(i32, @bitCast(@as(u32, 0xFFFFFFFF))), HRESULT_FROM_WIN32(0xFFFFFFFF));
    // The mapped code must be a failure code that carries the Win32 error.
    try std.testing.expect(FAILED(HRESULT_FROM_WIN32(5)));
    try std.testing.expectEqual(@as(u32, 5), WIN32_FROM_HRESULT(HRESULT_FROM_WIN32(5)));
}

test "the word and byte helpers match the SDK" {
    try std.testing.expectEqual(@as(u16, 0x5678), LOWORD(0x12345678));
    try std.testing.expectEqual(@as(u16, 0x1234), HIWORD(0x12345678));
    try std.testing.expectEqual(@as(u8, 0x34), LOBYTE(0x1234));
    try std.testing.expectEqual(@as(u8, 0x12), HIBYTE(0x1234));
    try std.testing.expectEqual(@as(i16, -1), SWORD(0x1234FFFF));
}

test "FIELD_OFFSET and SIZEOF match offsetof" {
    const Point = extern struct { x: i32, y: i32 };
    try std.testing.expectEqual(@as(usize, 0), FIELD_OFFSET(Point, "x"));
    try std.testing.expectEqual(@as(usize, 4), FIELD_OFFSET(Point, "y"));
    try std.testing.expectEqual(@as(usize, 8), SIZEOF(Point));
}

test "MAKEINTRESOURCE produces the id as the pointer value" {
    const r = MAKEINTRESOURCE(42);
    try std.testing.expectEqual(@as(usize, 42), @intFromPtr(r));
}
