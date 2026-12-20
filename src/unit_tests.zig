// SPDX-License-Identifier: ISC
//! Test aggregation entry point.
//!
//! Zig discovers tests only through imports reachable from the root source file.
//! Referencing every generator module here gives `zig build unit` one deep
//! interface over the generator's tests without changing production imports.
//! The runtime has its own root module because Zig does not permit `../`
//! imports outside the root module's source directory.

test {
    _ = @import("emit.zig");
    _ = @import("ir.zig");
    _ = @import("layout.zig");
    _ = @import("lower.zig");
    _ = @import("main.zig");
    _ = @import("md.zig");
    _ = @import("naming.zig");
    _ = @import("oom.zig");
    _ = @import("overrides.zig");
    _ = @import("zigtype.zig");
}
