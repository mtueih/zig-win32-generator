// SPDX-License-Identifier: ISC
// Layout fact list for the ABI check. tools/abi_check.py parses these S()/O() entries
// and turns them into comptime checks against the generated bindings and C static
// assertions against the Windows SDK headers.
const std = @import("std");
const win32 = @import("win32.zig");

fn S(comptime name: []const u8, comptime T: type) void {
    std.debug.print("size {s} {d} {d}\n", .{ name, @sizeOf(T), @alignOf(T) });
}
fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {
    std.debug.print("off {s} {s} {d}\n", .{ name, f, @offsetOf(T, f) });
}

pub fn main() void {
    S("GUID", win32.zig.Guid);
    const F = win32.foundation;
    S("RECT", F.RECT); O("RECT", F.RECT, "left"); O("RECT", F.RECT, "top"); O("RECT", F.RECT, "right"); O("RECT", F.RECT, "bottom");
    S("POINT", F.POINT); O("POINT", F.POINT, "x"); O("POINT", F.POINT, "y");
    S("SIZE", F.SIZE); O("SIZE", F.SIZE, "cx"); O("SIZE", F.SIZE, "cy");
    S("FILETIME", F.FILETIME); O("FILETIME", F.FILETIME, "dwLowDateTime"); O("FILETIME", F.FILETIME, "dwHighDateTime");
    S("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES); O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "nLength"); O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "lpSecurityDescriptor"); O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "bInheritHandle");
    const T = win32.system.threading;
    S("STARTUPINFOW", T.STARTUPINFOW); O("STARTUPINFOW", T.STARTUPINFOW, "cb"); O("STARTUPINFOW", T.STARTUPINFOW, "lpDesktop"); O("STARTUPINFOW", T.STARTUPINFOW, "dwFlags"); O("STARTUPINFOW", T.STARTUPINFOW, "wShowWindow"); O("STARTUPINFOW", T.STARTUPINFOW, "hStdInput");
    S("PROCESS_INFORMATION", T.PROCESS_INFORMATION); O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "hProcess"); O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "dwProcessId"); O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "dwThreadId");
    S("CRITICAL_SECTION", T.CRITICAL_SECTION);
    const W = win32.ui.windows_and_messaging;
    S("WNDCLASSEXW", W.WNDCLASSEXW); O("WNDCLASSEXW", W.WNDCLASSEXW, "cbSize"); O("WNDCLASSEXW", W.WNDCLASSEXW, "style"); O("WNDCLASSEXW", W.WNDCLASSEXW, "lpfnWndProc"); O("WNDCLASSEXW", W.WNDCLASSEXW, "hInstance"); O("WNDCLASSEXW", W.WNDCLASSEXW, "lpszClassName"); O("WNDCLASSEXW", W.WNDCLASSEXW, "hIconSm");
    S("MSG", W.MSG); O("MSG", W.MSG, "hwnd"); O("MSG", W.MSG, "message"); O("MSG", W.MSG, "wParam"); O("MSG", W.MSG, "lParam"); O("MSG", W.MSG, "time"); O("MSG", W.MSG, "pt");
    S("WNDCLASSW", W.WNDCLASSW);
    S("CREATESTRUCTW", W.CREATESTRUCTW);
    S("ACCEL", W.ACCEL);
    S("MENUITEMINFOW", W.MENUITEMINFOW);
    const G = win32.graphics.gdi;
    S("BITMAPFILEHEADER", G.BITMAPFILEHEADER); O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfType"); O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfSize"); O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfOffBits");
    S("BITMAPINFOHEADER", G.BITMAPINFOHEADER); O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biSize"); O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biWidth"); O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biCompression"); O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biClrImportant");
    S("DEVMODEW", G.DEVMODEW);
    S("TEXTMETRICW", G.TEXTMETRICW);
    S("LOGFONTW", G.LOGFONTW);
    S("PAINTSTRUCT", G.PAINTSTRUCT); O("PAINTSTRUCT", G.PAINTSTRUCT, "hdc"); O("PAINTSTRUCT", G.PAINTSTRUCT, "fErase"); O("PAINTSTRUCT", G.PAINTSTRUCT, "rcPaint");
    S("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT); O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "CtlType"); O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "hwndItem"); O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "rcItem"); O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "itemData");
    S("LVITEMW", win32.ui.controls.LVITEMW);
    S("TCITEMW", win32.ui.controls.TCITEMW);
    S("OPENFILENAMEW", win32.ui.controls.dialogs.OPENFILENAMEW);
    S("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW); O("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW, "dwFileAttributes"); O("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW, "cFileName");
    S("SYSTEM_INFO", win32.system.system_information.SYSTEM_INFO);
    S("MEMORY_BASIC_INFORMATION", win32.system.memory.MEMORY_BASIC_INFORMATION);
    S("EXCEPTION_RECORD", win32.system.diagnostics.debug.EXCEPTION_RECORD);
    S("IMAGE_SECTION_HEADER", win32.system.diagnostics.debug.IMAGE_SECTION_HEADER);
    S("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER); O("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER, "e_magic"); O("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER, "e_lfanew");
    S("OVERLAPPED", win32.system.io.OVERLAPPED); O("OVERLAPPED", win32.system.io.OVERLAPPED, "Internal"); O("OVERLAPPED", win32.system.io.OVERLAPPED, "InternalHigh");
    S("SOCKADDR_IN", win32.networking.win_sock.SOCKADDR_IN);
    S("WSADATA", win32.networking.win_sock.WSADATA);
    S("VARIANT", win32.system.variant.VARIANT);
    S("DISPPARAMS", win32.system.com.DISPPARAMS); O("DISPPARAMS", win32.system.com.DISPPARAMS, "rgvarg"); O("DISPPARAMS", win32.system.com.DISPPARAMS, "cArgs");
    S("NOTIFYICONDATAW", win32.ui.shell.NOTIFYICONDATAW);
}
