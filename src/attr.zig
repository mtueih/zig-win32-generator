// SPDX-License-Identifier: ISC
const std = @import("std");
const winmd = @import("winmd");
const md = @import("md.zig");
const sig = @import("sig.zig");

pub const Value = union(enum) {
    int: i64,
    uint: u64,
    string: ?[]const u8,
    bool_: bool,

    pub fn asInt(self: Value) i64 {
        return switch (self) {
            .int => |v| v,
            .uint => |v| @intCast(v),
            .bool_ => |v| @intFromBool(v),
            else => 0,
        };
    }
    pub fn asUint(self: Value) u64 {
        return switch (self) {
            .uint => |v| v,
            .int => |v| @bitCast(v),
            .bool_ => |v| @intFromBool(v),
            else => 0,
        };
    }
    pub fn asString(self: Value) ?[]const u8 {
        return switch (self) {
            .string => |v| v,
            else => null,
        };
    }
};

pub const NamedArg = struct {
    name: []const u8,
    value: Value,
};

pub const Attr = struct {
    ns: []const u8,
    /// type name without the trailing "Attribute"
    simple: []const u8,
    fixed: []const Value,
    named: []const NamedArg,

    pub fn get(self: *const Attr, name: []const u8) ?Value {
        for (self.named) |n| if (std.mem.eql(u8, n.name, name)) return n.value;
        return null;
    }
};

const CtorInfo = struct {
    ns: []const u8,
    simple: []const u8,
    params: []*sig.Type,
};

const VCursor = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn byte(self: *VCursor) !u8 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        const b = self.bytes[self.pos];
        self.pos += 1;
        return b;
    }
    fn take(self: *VCursor, n: usize) ![]const u8 {
        if (self.pos + n > self.bytes.len) return error.Truncated;
        const s = self.bytes[self.pos..][0..n];
        self.pos += n;
        return s;
    }
    fn uint(self: *VCursor) !u32 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        const first = self.bytes[self.pos];
        const len: usize = @intFromEnum(winmd.decodeSigUnsignedLen(first));
        if (self.pos + len > self.bytes.len) return error.Truncated;
        const v = winmd.decodeSigUnsigned(self.bytes[self.pos..]);
        self.pos += len;
        return @intCast(v);
    }
    fn serString(self: *VCursor) !?[]const u8 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        if (self.bytes[self.pos] == 0xFF) {
            self.pos += 1;
            return null;
        }
        const n = try self.uint();
        const s = try self.take(n);
        return s;
    }
    fn readInt(self: *VCursor, n: usize, signed: bool) !Value {
        const b = try self.take(n);
        return switch (n) {
            1 => if (signed) .{ .int = @as(i8, @bitCast(b[0])) } else .{ .uint = b[0] },
            2 => blk: {
                const u = std.mem.readInt(u16, b[0..2], .little);
                break :blk if (signed) .{ .int = @as(i16, @bitCast(u)) } else .{ .uint = u };
            },
            4 => blk: {
                const u = std.mem.readInt(u32, b[0..4], .little);
                break :blk if (signed) .{ .int = @as(i32, @bitCast(u)) } else .{ .uint = u };
            },
            8 => blk: {
                const u = std.mem.readInt(u64, b[0..8], .little);
                break :blk if (signed) .{ .int = @bitCast(u) } else .{ .uint = u };
            },
            else => error.Truncated,
        };
    }
    fn readPrim(self: *VCursor, et: u8, signed_hint: ?bool) !Value {
        return switch (et) {
            0x02 => .{ .bool_ = (try self.byte()) != 0 },
            0x03 => try self.readInt(2, false), // char (UTF-16)
            0x04 => try self.readInt(1, true),
            0x05 => try self.readInt(1, false),
            0x06 => try self.readInt(2, signed_hint orelse true),
            0x07 => try self.readInt(2, false),
            0x08 => try self.readInt(4, signed_hint orelse true),
            0x09 => try self.readInt(4, false),
            0x0a => try self.readInt(8, true),
            0x0b => try self.readInt(8, false),
            0x0c => try self.readInt(4, false), // float bits (unused by Win32 metadata)
            0x0d => try self.readInt(8, false),
            0x0e => .{ .string = try self.serString() },
            else => error.Unsupported,
        };
    }
};

fn simpleAttrName(name: []const u8) []const u8 {
    if (std.mem.endsWith(u8, name, "Attribute")) return name[0 .. name.len - "Attribute".len];
    return name;
}

pub const AttrMap = struct {
    map: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(Attr)) = .{},
    failed: u32 = 0,
    total: u32 = 0,

    pub fn attrsFor(self: *const AttrMap, table: ParentTable, index: u32) []const Attr {
        const key = md.parentKey(@intFromEnum(table), index);
        if (self.map.get(key)) |list| return list.items;
        return &.{};
    }

    pub fn has(self: *const AttrMap, table: ParentTable, index: u32, simple: []const u8) bool {
        for (self.attrsFor(table, index)) |*a| {
            if (std.mem.eql(u8, a.simple, simple)) return true;
        }
        return false;
    }

    pub fn find(self: *const AttrMap, table: ParentTable, index: u32, simple: []const u8) ?*const Attr {
        for (self.attrsFor(table, index)) |*a| {
            if (std.mem.eql(u8, a.simple, simple)) return a;
        }
        return null;
    }
};

/// Custom attribute parent table numbering from ECMA-335 (matches CustomAttrParent.Table).
pub const ParentTable = enum(u5) {
    MethodDef = 0,
    Field = 1,
    TypeRef = 2,
    TypeDef = 3,
    Param = 4,
    InterfaceImpl = 5,
    MemberRef = 6,
    Module = 7,
    Permission = 8,
    Property = 9,
    Event = 10,
    StandAloneSig = 11,
    ModuleRef = 12,
    TypeSpec = 13,
    Assembly = 14,
    AssemblyRef = 15,
    File = 16,
    ExportedType = 17,
    ManifestResource = 18,
    GenericParam = 19,
    GenericParamConstraint = 20,
    MethodSpec = 21,
};

fn ctorInfo(arena: std.mem.Allocator, ctx: *const md.Context, asm_id: usize, method: winmd.CustomAttrMethod, cache: *std.AutoHashMapUnmanaged(u64, ?CtorInfo)) ?CtorInfo {
    const table_raw: u8 = @intCast(@intFromEnum(method.table));
    const idx = method.index.asIndex() orelse return null;
    const key: u64 = (@as(u64, @intCast(asm_id)) << 48) | (@as(u64, table_raw) << 40) | idx;
    if (cache.get(key)) |cached| return cached;
    var info: ?CtorInfo = null;
    if (table_raw == 3) { // MemberRef
        if (idx < ctx.tables.row_counts.MemberRef) {
            const mr = ctx.tables.row(.MemberRef, @intCast(idx));
            const parent_table: u3 = @intCast(@intFromEnum(mr.parent.table));
            const pidx = mr.parent.index.asIndex() orelse 0;
            const owner: md.Name = switch (parent_table) {
                0 => ctx.typeDefName(@intCast(pidx)),
                1 => ctx.typeRefName(@intCast(pidx)),
                else => .{ .ns = "", .name = "" },
            };
            if (owner.name.len > 0) {
                const blob = ctx.blob(mr.signature);
                if (sig.decodeMethod(arena, ctx, blob)) |m| {
                    info = .{ .ns = owner.ns, .simple = simpleAttrName(owner.name), .params = m.params };
                } else |_| {}
            }
        }
    } else if (table_raw == 2) { // MethodDef
        if (idx < ctx.tables.row_counts.MethodDef) {
            const mrow = ctx.tables.row(.MethodDef, @intCast(idx));
            const owner_idx = ctx.method_owner[@intCast(idx)];
            if (owner_idx != std.math.maxInt(u32)) {
                const owner = ctx.typeDefName(owner_idx);
                const blob = ctx.blob(mrow.signature);
                if (sig.decodeMethod(arena, ctx, blob)) |m| {
                    info = .{ .ns = owner.ns, .simple = simpleAttrName(owner.name), .params = m.params };
                } else |_| {}
            }
        }
    }
    cache.put(arena, key, info) catch @panic("oom");
    return info;
}

/// ECMA-335 II.23.3 custom attribute value decoding driven by the constructor signature.
fn decodeValue(arena: std.mem.Allocator, info: CtorInfo, blob: []const u8) !Attr {
    var cur: VCursor = .{ .bytes = blob };
    const prolog = std.mem.readInt(u16, (try cur.take(2))[0..2], .little);
    if (prolog != 0x0001) return error.BadProlog;

    var fixed: std.ArrayList(Value) = .empty;
    const unwrap = struct {
        fn f(t: *const sig.Type) *const sig.Type {
            var p = t;
            while (p.* == .cmod) p = p.cmod.child;
            return p;
        }
    }.f;

    for (info.params) |pt| {
        const t = unwrap(pt);
        const v: Value = switch (t.*) {
            .prim => |p| switch (p) {
                .void_ => return error.Unsupported,
                .boolean => .{ .bool_ = (try cur.byte()) != 0 },
                .char => try cur.readInt(2, false),
                .i1 => try cur.readInt(1, true),
                .u1 => try cur.readInt(1, false),
                .i2 => try cur.readInt(2, true),
                .u2 => try cur.readInt(2, false),
                .i4 => try cur.readInt(4, true),
                .u4 => try cur.readInt(4, false),
                .i8 => try cur.readInt(8, true),
                .u8 => try cur.readInt(8, false),
                .r4 => blk: {
                    const b = try cur.take(4);
                    break :blk .{ .uint = std.mem.readInt(u32, b[0..4], .little) };
                },
                .r8 => blk: {
                    const b = try cur.take(8);
                    break :blk .{ .uint = std.mem.readInt(u64, b[0..8], .little) };
                },
                .string => .{ .string = try cur.serString() },
                .object, .typedref, .intptr, .uintptr => return error.Unsupported,
            },
            .named => blk: {
                const rawv = (try cur.readInt(4, false)).asUint();
                break :blk .{ .int = @as(i32, @bitCast(@as(u32, @truncate(rawv)))) };
            },
            .array, .szarray => return error.Unsupported,
            else => return error.Unsupported,
        };
        try fixed.append(arena, v);
    }

    var named: std.ArrayList(NamedArg) = .empty;
    const named_count = std.mem.readInt(u16, (try cur.take(2))[0..2], .little);
    var i: u16 = 0;
    while (i < named_count) : (i += 1) {
        _ = try cur.byte(); // 0x53 FIELD / 0x54 PROPERTY
        const et = try cur.byte();
        if (et == 0x55) _ = try cur.serString(); // enum type name precedes the argument name
        const name = (try cur.serString()) orelse return error.Unsupported;
        const v: Value = switch (et) {
            0x55 => try cur.readInt(4, true),
            0x50 => .{ .string = try cur.serString() }, // System.Type serialized as string
            0x1d => return error.Unsupported,
            else => try cur.readPrim(et, null),
        };
        try named.append(arena, .{ .name = name, .value = v });
    }

    return .{ .ns = info.ns, .simple = info.simple, .fixed = fixed.items, .named = named.items };
}

pub fn build(arena: std.mem.Allocator, bundle: *const md.Bundle, diag: ?*std.ArrayList(u8)) !AttrMap {
    var result: AttrMap = .{};
    var cache: std.AutoHashMapUnmanaged(u64, ?CtorInfo) = .{};
    var failures: u32 = 0;
    var idx: u32 = 0;
    const total = bundle.count(.CustomAttr);
    while (idx < total) : (idx += 1) {
        const asm_id = bundle.asmOf(.CustomAttr, idx);
        const ctx = bundle.ctxOf(.CustomAttr, idx);
        const ca = bundle.row(.CustomAttr, idx);
        result.total += 1;
        const info = ctorInfo(arena, ctx, asm_id, ca.method, &cache) orelse {
            result.failed += 1;
            failures += 1;
            continue;
        };
        const blob = ctx.blob(ca.value);
        const attr = decodeValue(arena, info, blob) catch |err| {
            result.failed += 1;
            failures += 1;
            if (diag) |d| {
                if (failures <= 40) d.print(arena, "attr decode failed: {s}.{s} err={s} blob={x}\n", .{ info.ns, info.simple, @errorName(err), blob[0..@min(blob.len, 48)] }) catch {};
            }
            continue;
        };
        const parent_idx = ca.parent.index.asIndex() orelse continue;
        const parent_global = bundle.parentGlobal(@intFromEnum(ca.parent.table), asm_id, @intCast(parent_idx)) orelse continue;
        const key = md.parentKey(@intFromEnum(ca.parent.table), parent_global);
        const gop = try result.map.getOrPut(arena, key);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(arena, attr);
    }
    return result;
}
