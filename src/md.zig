// SPDX-License-Identifier: ISC
//! Compatibility facade over the IR model for the lowering/emission stages.
//! The binary WinMD reader has been removed; all metadata now comes from ir.zig.
const ir = @import("ir.zig");
const oom = @import("oom.zig");

pub const Bundle = ir.Bundle;
pub const Name = ir.Name;
pub const Table = ir.Table;
pub const Record = ir.Record;
pub const Handle = ir.Handle;
pub const RowRange = ir.RowRange;
pub const Type = ir.Type;
pub const MethodSig = ir.MethodSig;
pub const Prim = ir.Prim;
pub const ValueNode = ir.ValueNode;
pub const AttrMap = ir.AttrMap;
pub const Attr = ir.Attr;
pub const AttrValue = ir.AttrValue;
pub const NamedArg = ir.NamedArg;

pub const parentKey = ir.parentKey;
pub const constUnsigned = ir.constUnsigned;

pub fn tryNameJoin(arena: std.mem.Allocator, a: []const u8, b: []const u8) []const u8 {
    return std.fmt.allocPrint(arena, "{s}.{s}", .{ a, b }) catch oom.fail();
}

const std = @import("std");
