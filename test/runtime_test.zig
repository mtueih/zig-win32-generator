// SPDX-License-Identifier: ISC
// Windows x86_64 runtime smoke test for the generated bindings.
// Run from the generated package's src directory (see tools/Invoke-Tests.ps1).
const std = @import("std");
const win32 = @import("root.zig");

pub fn main() !void {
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

    std.debug.print("runtime smoke OK: pid={d} ticks={d} written={d}\n", .{ pid, ticks, written });
}
