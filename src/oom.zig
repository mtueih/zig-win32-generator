// SPDX-License-Identifier: ISC
//! The single out-of-memory exit path of the generator.
//!
//! The generator allocates almost everything from one arena, so an allocation
//! failure is always fatal. The question is only how it is reported.
//!
//! `@panic("oom")` was used in every module, which produced a panic trace
//! instead of a diagnostic and hid the fact that the tool simply ran out of
//! memory. The rest of the generator reports a problem by printing a
//! diagnostic and exiting with a fixed status, so the allocation failure does
//! the same: one message, one exit code, no stack trace noise.
//!
//! The exit code is `1`, the same code the CLI uses for every other failure,
//! so a caller cannot tell an allocation failure from a rejected IR file
//! except by reading the message.

const std = @import("std");

/// Exit code used for every fatal condition of the generator.
pub const exit_code: u8 = 1;

/// Report an allocation failure and end the process.
pub fn fail() noreturn {
    std.debug.print(
        "win32zig: out of memory\n" ++
            "  the generator allocates the whole IR and the whole output tree from one arena\n" ++
            "  free memory or run the generator on a machine with more of it\n",
        .{},
    );
    std.process.exit(exit_code);
}
