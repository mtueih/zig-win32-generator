// SPDX-License-Identifier: ISC
//! A minimal consumer of the generated bindings.
//!
//! Build it against a generated package:
//!
//! ```text
//! zig build-exe examples/hello_world.zig
//! ```
//!
//! or, from a project that depends on the package, import it by name:
//!
//! ```zig
//! const win32 = @import("win32");
//! ```
//!
//! The example deliberately uses only the parts a caller meets first: a
//! constant, an enumeration, a record, and a function.

const std = @import("std");

// The example works in two places: inside a generated package, where the
// bindings are the sibling `root.zig`, and in a project that depends on the
// package, where they are imported by name. The build file chooses.
const win32 = @import("win32");

pub fn main() !void {
    // An enumeration. The values are the SDK's, not the generator's.
    const message_box = win32.ui.windows_and_messaging;
    std.debug.print("MB_YESNO is {d}\n", .{@intFromEnum(message_box.MESSAGEBOX_STYLE.MB_YESNO)});

    // A record. Its layout is the Windows ABI's, and the generated tree
    // proves it with a comptime assertion.
    var info: win32.system.system_information.SYSTEM_INFO = undefined;
    win32.system.system_information.GetSystemInfo(&info);
    std.debug.print("processor count: {d}\n", .{info.dwNumberOfProcessors});

    // A macro. A C macro has no metadata representation, so the hand-written
    // helper module provides it with the SDK's semantics.
    std.debug.print("success of S_OK: {}\n", .{win32.macros.SUCCEEDED(win32.macros.S_OK)});
    std.debug.print("HRESULT_FROM_WIN32(5) is a failure: {}\n", .{win32.macros.FAILED(win32.macros.HRESULT_FROM_WIN32(5))});

    // A function. The calling convention is the SDK's.
    const handle = win32.system.console.GetStdHandle(.STD_OUTPUT_HANDLE);
    if (handle == null) {
        std.debug.print("no standard output handle\n", .{});
        return;
    }
    const message = "hello from the win32 bindings\n";
    var written: u32 = 0;
    _ = win32.storage.file_system.WriteFile(
        handle,
        @ptrCast(&message),
        @intCast(message.len),
        &written,
        null,
    );
    std.debug.print("wrote {d} bytes\n", .{written});
}
