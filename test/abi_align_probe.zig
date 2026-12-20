// SPDX-License-Identifier: ISC
// Layout probe for the alignment-critical records the exhaustive ABI check
// flagged. It prints the size and alignment the *generated* bindings have, so
// the two sides can be compared directly.
//
// Run from the generated package's src directory.
const std = @import("std");
const win32 = @import("root.zig");

fn P(comptime name: []const u8, comptime T: type) void {
    std.debug.print("{s} {d} {d}\n", .{ name, @sizeOf(T), @alignOf(T) });
}

pub fn main() void {
    const D = win32.system.diagnostics.debug;
    const K = win32.system.kernel;
    const M = win32.system.memory;

    P("ACTIVATION_CONTEXT_COMPATIBILITY_INFORMATION", win32.system.application_installation_and_servicing.ACTIVATION_CONTEXT_COMPATIBILITY_INFORMATION);
    P("ATTACH_VIRTUAL_DISK_PARAMETERS", win32.storage.vhd.ATTACH_VIRTUAL_DISK_PARAMETERS);
    P("COMPATIBILITY_CONTEXT_ELEMENT", win32.system.application_installation_and_servicing.COMPATIBILITY_CONTEXT_ELEMENT);
    P("EMREXTCREATEPEN", win32.graphics.gdi.EMREXTCREATEPEN);
    P("MEMORY_BASIC_INFORMATION64", M.MEMORY_BASIC_INFORMATION64);
    P("POWER_SESSION_RIT_STATE", win32.system.power.POWER_SESSION_RIT_STATE);
    P("SCRUB_DATA_INPUT", win32.system.system_services.SCRUB_DATA_INPUT);
    P("SLIST_ENTRY", K.SLIST_ENTRY);
    P("SLIST_HEADER", K.SLIST_HEADER);
    P("TIMECAPS", win32.media.TIMECAPS);
    P("M128A", D.M128A);
    P("ARM64_NT_NEON128", D.ARM64_NT_NEON128);
    P("XSAVE_AREA_HEADER", D.XSAVE_AREA_HEADER);
    P("XSAVE_FORMAT", D.XSAVE_FORMAT);
}
