// SPDX-License-Identifier: ISC
// Windows x86_64 runtime smoke test for the generated bindings.
// Run from the generated package's src directory (see tools/Invoke-Tests.ps1).
const std = @import("std");
const builtin = @import("builtin");
const win32 = @import("root.zig");

fn ok(hr: win32.zig.HRESULT) bool {
    return hr >= 0;
}

fn queryInterface(comptime T: type, unknown: *const win32.system.com.IUnknown, iid: *const win32.zig.Guid) !*const T {
    var raw: *anyopaque = undefined;
    const hr = unknown.QueryInterface(iid, &raw);
    if (!ok(hr)) return error.QueryInterfaceFailed;
    return @ptrCast(@alignCast(raw));
}

fn releaseUnknown(unknown: *const win32.system.com.IUnknown) void {
    _ = unknown.Release();
}

fn testComRuntime() !void {
    const Com = win32.system.com;
    const Imaging = win32.graphics.imaging;
    const init_hr = Com.CoInitializeEx(null, @backingInt(Com.COINIT.COINIT_MULTITHREADED));
    // S_FALSE means this thread was already initialized; both are success.
    if (!ok(init_hr)) return error.CoInitializeFailed;
    defer Com.CoUninitialize();

    // WIC is an in-process system factory with no UI or device dependency.
    // CLSID_WICImagingFactory is a stable Windows component GUID.
    const clsid = win32.zig.Guid.initString("cacaf262-9370-4615-a13b-9f5539da4c0a");
    var factory_raw: *anyopaque = undefined;
    const create_hr = Com.CoCreateInstance(
        &clsid,
        null,
        .CLSCTX_INPROC_SERVER,
        Imaging.IID_IWICImagingFactory,
        &factory_raw,
    );
    if (!ok(create_hr)) return error.CoCreateInstanceFailed;
    const factory: *const Imaging.IWICImagingFactory = @ptrCast(@alignCast(factory_raw));
    defer releaseUnknown(@ptrCast(factory));

    const factory_unknown: *const Com.IUnknown = @ptrCast(factory);
    const before = factory_unknown.AddRef();
    if (before == 0) return error.BadAddRef;
    const after = factory_unknown.Release();
    if (after + 1 != before) return error.BadRelease;

    const qi = try queryInterface(Imaging.IWICImagingFactory, factory_unknown, Imaging.IID_IWICImagingFactory);
    defer releaseUnknown(@ptrCast(qi));
    if (@intFromPtr(qi) != @intFromPtr(factory)) return error.BadQueryInterfaceIdentity;

    // Enumerate decoder components in bounded batches. The output array has
    // exactly celt slots; fetched must never exceed capacity, and every
    // returned interface is released, including on S_FALSE partial batches.
    var enum_raw: ?*Com.IEnumUnknown = null;
    const enum_hr = factory.CreateComponentEnumerator(@backingInt(Imaging.WICComponentType.WICDecoder), 0, &enum_raw);
    if (!ok(enum_hr) or enum_raw == null) return error.CreateEnumeratorFailed;
    const enumerator = enum_raw.?;
    defer releaseUnknown(@ptrCast(enumerator));

    var total: u32 = 0;
    var batch: [3]?*Com.IUnknown = undefined;
    while (true) {
        var fetched: u32 = 0;
        const hr = enumerator.Next(batch.len, &batch[0], &fetched);
        if (!ok(hr)) return error.EnumNextFailed;
        if (fetched > batch.len) return error.EnumCapacityOverflow;
        for (batch[0..fetched]) |item| if (item) |ptr| releaseUnknown(@ptrCast(ptr));
        total += fetched;
        if (hr == 1) break; // S_FALSE: fewer than requested; fetched is valid.
        if (fetched < batch.len) break;
        if (total > 4096) return error.EnumRunaway;
    }
    if (total == 0) return error.EmptyDecoderEnumeration;
}

pub fn main() !void {
    const CommFlags = win32.devices.communication.PURGE_COMM_FLAGS;
    const flags = CommFlags.fromInt(0x3);
    if (flags.toInt() != 0x3 or !flags.contains(CommFlags.fromInt(0x1))) return error.BadFlagConversion;
    if (flags.unionWith(CommFlags.fromInt(0x4)).toInt() != 0x7) return error.BadFlagUnion;

    const pid = win32.system.threading.GetCurrentProcessId();
    if (pid == 0) return error.BadProcessId;

    const ticks = win32.system.system_information.GetTickCount64();
    if (ticks == 0) return error.BadTickCount;

    win32.foundation.SetLastError(.ERROR_ACCESS_DENIED);
    if (win32.foundation.GetLastError() != .ERROR_ACCESS_DENIED) return error.BadLastError;

    const invalid: ?std.os.windows.HANDLE = win32.foundation.INVALID_HANDLE_VALUE;
    const h = win32.storage.file_system.CreateFileA(
        "C:\\__win32zig_no_such_file__.tmp",
        0,
        .FILE_SHARE_NONE,
        null,
        .OPEN_EXISTING,
        .FILE_ATTRIBUTE_NORMAL,
        null,
    );
    if (h != invalid) return error.BadInvalidHandle;
    if (win32.foundation.GetLastError() != .ERROR_FILE_NOT_FOUND) return error.BadFileError;

    if (win32.system.library_loader.GetModuleHandleW(null) == null) return error.NoModuleHandle;

    var si: win32.system.system_information.SYSTEM_INFO = undefined;
    win32.system.system_information.GetSystemInfo(&si);

    var wide: [16:0]u16 = undefined;
    const written = win32.globalization.MultiByteToWideChar(65001, .{}, "win32zig", -1, &wide, 16);
    if (written <= 0) return error.BadWideConversion;

    const g = win32.zig.Guid.initString("00112233-4455-6677-8899-aabbccddeeff");
    if (g.Data1 != 0x00112233) return error.BadGuid;

    if (builtin.target.os.tag == .windows and builtin.target.cpu.arch == .x86_64) {
        try testComRuntime();
    }

    std.debug.print("runtime smoke OK: pid={d} ticks={d} written={d} com=enabled\n", .{ pid, ticks, written });
}
