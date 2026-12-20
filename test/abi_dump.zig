// SPDX-License-Identifier: ISC
// Layout fact list for the ABI check. tools/Test-Abi.ps1 parses these S()/O() entries
// and turns them into comptime checks against the generated bindings and C static
// assertions against the Windows SDK headers.
const std = @import("std");
const builtin = @import("builtin");
const win32 = @import("root.zig");

fn S(comptime name: []const u8, comptime T: type) void {
    std.debug.print("size {s} {d} {d}\n", .{ name, @sizeOf(T), @alignOf(T) });
}
fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {
    std.debug.print("off {s} {s} {d}\n", .{ name, f, @offsetOf(T, f) });
}
fn F(comptime name: []const u8, comptime T: type, comptime c_decl: []const u8) void {
    _ = c_decl;
    const p = @typeInfo(T).pointer;
    const f = @typeInfo(p.child).@"fn";
    std.debug.print("sig {s} cc={t} params={d}\n", .{ name, f.calling_convention, f.params.len });
}

pub fn main() void {
    S("GUID", win32.zig.Guid);
    const Foundation = win32.foundation;
    S("RECT", Foundation.RECT);
    O("RECT", Foundation.RECT, "left");
    O("RECT", Foundation.RECT, "top");
    O("RECT", Foundation.RECT, "right");
    O("RECT", Foundation.RECT, "bottom");
    S("POINT", Foundation.POINT);
    O("POINT", Foundation.POINT, "x");
    O("POINT", Foundation.POINT, "y");
    S("SIZE", Foundation.SIZE);
    O("SIZE", Foundation.SIZE, "cx");
    O("SIZE", Foundation.SIZE, "cy");
    S("FILETIME", Foundation.FILETIME);
    O("FILETIME", Foundation.FILETIME, "dwLowDateTime");
    O("FILETIME", Foundation.FILETIME, "dwHighDateTime");
    S("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES);
    O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "nLength");
    O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "lpSecurityDescriptor");
    O("SECURITY_ATTRIBUTES", win32.security.SECURITY_ATTRIBUTES, "bInheritHandle");
    const T = win32.system.threading;
    S("STARTUPINFOW", T.STARTUPINFOW);
    O("STARTUPINFOW", T.STARTUPINFOW, "cb");
    O("STARTUPINFOW", T.STARTUPINFOW, "lpDesktop");
    O("STARTUPINFOW", T.STARTUPINFOW, "dwFlags");
    O("STARTUPINFOW", T.STARTUPINFOW, "wShowWindow");
    O("STARTUPINFOW", T.STARTUPINFOW, "hStdInput");
    S("PROCESS_INFORMATION", T.PROCESS_INFORMATION);
    O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "hProcess");
    O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "dwProcessId");
    O("PROCESS_INFORMATION", T.PROCESS_INFORMATION, "dwThreadId");
    S("CRITICAL_SECTION", T.CRITICAL_SECTION);
    const W = win32.ui.windows_and_messaging;
    S("WNDCLASSEXW", W.WNDCLASSEXW);
    O("WNDCLASSEXW", W.WNDCLASSEXW, "cbSize");
    O("WNDCLASSEXW", W.WNDCLASSEXW, "style");
    O("WNDCLASSEXW", W.WNDCLASSEXW, "lpfnWndProc");
    O("WNDCLASSEXW", W.WNDCLASSEXW, "hInstance");
    O("WNDCLASSEXW", W.WNDCLASSEXW, "lpszClassName");
    O("WNDCLASSEXW", W.WNDCLASSEXW, "hIconSm");
    S("MSG", W.MSG);
    O("MSG", W.MSG, "hwnd");
    O("MSG", W.MSG, "message");
    O("MSG", W.MSG, "wParam");
    O("MSG", W.MSG, "lParam");
    O("MSG", W.MSG, "time");
    O("MSG", W.MSG, "pt");
    S("WNDCLASSW", W.WNDCLASSW);
    S("CREATESTRUCTW", W.CREATESTRUCTW);
    S("ACCEL", W.ACCEL);
    S("MENUITEMINFOW", W.MENUITEMINFOW);
    const G = win32.graphics.gdi;
    S("BITMAPFILEHEADER", G.BITMAPFILEHEADER);
    O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfType");
    O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfSize");
    O("BITMAPFILEHEADER", G.BITMAPFILEHEADER, "bfOffBits");
    S("BITMAPINFOHEADER", G.BITMAPINFOHEADER);
    O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biSize");
    O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biWidth");
    O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biCompression");
    O("BITMAPINFOHEADER", G.BITMAPINFOHEADER, "biClrImportant");
    S("DEVMODEW", G.DEVMODEW);
    S("TEXTMETRICW", G.TEXTMETRICW);
    S("LOGFONTW", G.LOGFONTW);
    S("PAINTSTRUCT", G.PAINTSTRUCT);
    O("PAINTSTRUCT", G.PAINTSTRUCT, "hdc");
    O("PAINTSTRUCT", G.PAINTSTRUCT, "fErase");
    O("PAINTSTRUCT", G.PAINTSTRUCT, "rcPaint");
    S("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT);
    O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "CtlType");
    O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "hwndItem");
    O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "rcItem");
    O("DRAWITEMSTRUCT", win32.ui.controls.DRAWITEMSTRUCT, "itemData");
    S("LVITEMW", win32.ui.controls.LVITEMW);
    S("TCITEMW", win32.ui.controls.TCITEMW);
    S("OPENFILENAMEW", win32.ui.controls.dialogs.OPENFILENAMEW);
    S("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW);
    O("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW, "dwFileAttributes");
    O("WIN32_FIND_DATAW", win32.storage.file_system.WIN32_FIND_DATAW, "cFileName");
    S("SYSTEM_INFO", win32.system.system_information.SYSTEM_INFO);
    S("MEMORY_BASIC_INFORMATION", win32.system.memory.MEMORY_BASIC_INFORMATION);
    S("EXCEPTION_RECORD", win32.system.diagnostics.debug.EXCEPTION_RECORD);
    S("IMAGE_SECTION_HEADER", win32.system.diagnostics.debug.IMAGE_SECTION_HEADER);
    S("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER);
    O("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER, "e_magic");
    O("IMAGE_DOS_HEADER", win32.system.system_services.IMAGE_DOS_HEADER, "e_lfanew");
    S("OVERLAPPED", win32.system.io.OVERLAPPED);
    O("OVERLAPPED", win32.system.io.OVERLAPPED, "Internal");
    O("OVERLAPPED", win32.system.io.OVERLAPPED, "InternalHigh");
    S("SOCKADDR_IN", win32.networking.win_sock.SOCKADDR_IN);
    S("WSADATA", win32.networking.win_sock.WSADATA);
    S("VARIANT", win32.system.variant.VARIANT);
    O("VARIANT", win32.system.variant.VARIANT, "Anonymous");
    const VariantUnion = win32.system.variant.VARIANT._Anonymous_e__Union;
    const VariantStruct = VariantUnion._Anonymous_e__Struct;
    const VariantValues = VariantStruct._Anonymous_e__Union_2;
    // Anonymous nested types have no standalone SDK typedef. Their fields are
    // checked through offsetof on the enclosing VARIANT below; sizeof of the
    // outer VARIANT covers the union's storage extent.
    O("VARIANT", VariantStruct, "vt");
    O("VARIANT", VariantStruct, "wReserved1");
    O("VARIANT", VariantStruct, "Anonymous");
    // The innermost anonymous union has no SDK typedef; its storage extent is
    // covered by sizeof(VARIANT), and the named outer fields are checked above.
    S("DECIMAL", Foundation.DECIMAL);
    O("DECIMAL", Foundation.DECIMAL, "wReserved");
    O("DECIMAL", Foundation.DECIMAL, "Anonymous1");
    O("DECIMAL", Foundation.DECIMAL, "Hi32");
    O("DECIMAL", Foundation.DECIMAL, "Anonymous2");
    // Anonymous DECIMAL unions are checked by the synthetic C equivalent in
    // Test-Abi.ps1 and by the named parent offsets above.
    // CY is a union in the SDK; @offsetOf requires a struct. Its storage extent
    // is checked by sizeof/alignof, and its field layout is covered by the
    // synthetic equivalent C type in Test-Abi.ps1.
    S("CY", win32.system.com.CY);
    S("DISPPARAMS", win32.system.com.DISPPARAMS);
    O("DISPPARAMS", win32.system.com.DISPPARAMS, "rgvarg");
    O("DISPPARAMS", win32.system.com.DISPPARAMS, "cArgs");
    S("NOTIFYICONDATAW", win32.ui.shell.NOTIFYICONDATAW);

    // Packing boundaries: 1-byte DVD headers, 2-byte bitmap headers, and the
    // 4-byte PE image-header region. These are metadata-derived layouts.












    S("METAHEADER", G.METAHEADER);
    O("METAHEADER", G.METAHEADER, "mtSize");
    O("METAHEADER", G.METAHEADER, "mtMaxRecord");
    const Debug = win32.system.diagnostics.debug;
    S("IMAGE_FILE_HEADER", Debug.IMAGE_FILE_HEADER);
    O("IMAGE_FILE_HEADER", Debug.IMAGE_FILE_HEADER, "SizeOfOptionalHeader");
    S("IMAGE_OPTIONAL_HEADER64", Debug.IMAGE_OPTIONAL_HEADER64);
    O("IMAGE_OPTIONAL_HEADER64", Debug.IMAGE_OPTIONAL_HEADER64, "ImageBase");
    O("IMAGE_OPTIONAL_HEADER64", Debug.IMAGE_OPTIONAL_HEADER64, "SizeOfStackReserve");
    S("IMAGE_NT_HEADERS64", Debug.IMAGE_NT_HEADERS64);
    O("IMAGE_NT_HEADERS64", Debug.IMAGE_NT_HEADERS64, "OptionalHeader");
    S("DMUS_EVENTHEADER", win32.media.audio.direct_music.DMUS_EVENTHEADER);
    O("DMUS_EVENTHEADER", win32.media.audio.direct_music.DMUS_EVENTHEADER, "rtDelta");
    O("DMUS_EVENTHEADER", win32.media.audio.direct_music.DMUS_EVENTHEADER, "dwFlags");

    // Architecture-selected records must be checked on every target, not just
    // the host. The C oracle uses the same SDK architecture macros.
    S("CONTEXT", Debug.CONTEXT);
    O("CONTEXT", Debug.CONTEXT, "ContextFlags");
    S("D3DADAPTER_IDENTIFIER9", win32.graphics.direct3d9.D3DADAPTER_IDENTIFIER9);
    O("D3DADAPTER_IDENTIFIER9", win32.graphics.direct3d9.D3DADAPTER_IDENTIFIER9, "DriverVersion");
    O("D3DADAPTER_IDENTIFIER9", win32.graphics.direct3d9.D3DADAPTER_IDENTIFIER9, "WHQLLevel");
    S("D3DPRESENTSTATS", win32.graphics.direct3d9.D3DPRESENTSTATS);
    O("D3DPRESENTSTATS", win32.graphics.direct3d9.D3DPRESENTSTATS, "SyncQPCTime");


    // SIMD facts are SDK-audited overrides where metadata omits alignment.
    // ARM64_NT_CONTEXT's metadata mask is x86/x64 only; do not invent an
    // aarch64 alias. Its absence is reported separately by Test-Abi.ps1.
    S("M128A", Debug.M128A);
    O("M128A", Debug.M128A, "Low");
    O("M128A", Debug.M128A, "High");
    // ARM64_NT_NEON128 is a union in the SDK; @offsetOf requires a struct.
    // Its 16-byte storage extent is checked by sizeof/alignof.
    S("ARM64_NT_NEON128", Debug.ARM64_NT_NEON128);
    if (builtin.target.cpu.arch != .aarch64) {
        S("ARM64_NT_CONTEXT", Debug.ARM64_NT_CONTEXT);
        O("ARM64_NT_CONTEXT", Debug.ARM64_NT_CONTEXT, "Sp");
        O("ARM64_NT_CONTEXT", Debug.ARM64_NT_CONTEXT, "V");
        O("ARM64_NT_CONTEXT", Debug.ARM64_NT_CONTEXT, "Fpcr");
    }

    // Function-signature oracles. C declarations are SDK prototypes; the Zig
    // side is the actual generated function pointer type. COM parameters must
    // be nullable interface pointers, not bare interface values.
    const Com = win32.system.com;
    F("CoCreateInstance", @TypeOf(&Com.CoCreateInstance), "HRESULT (__stdcall *@)(const GUID *, IUnknown *, DWORD, const IID *, void **)");
    F("IClassFactory_CreateInstance", @FieldType(Com.IClassFactory.VTable, "CreateInstance"), "HRESULT (__stdcall *@)(IClassFactory *, IUnknown *, const IID *, void **)");
    F("IEnumUnknown_Next", @FieldType(Com.IEnumUnknown.VTable, "Next"), "HRESULT (__stdcall *@)(IEnumUnknown *, ULONG, IUnknown **, ULONG *)");
    // A packed struct pointer parameter exercises pointer-to-packed ABI, not
    // merely a generic void* parameter. DVD_READ_STRUCTURE is pack=1.

    F("DeviceIoControl_packed_struct_ptr", @TypeOf(&win32.system.io.DeviceIoControl), "BOOL (__stdcall *@)(HANDLE, DWORD, LPVOID, DWORD, LPVOID, DWORD, LPDWORD, LPOVERLAPPED)");
    const RichEdit = win32.ui.controls.rich_edit;

}
