// SPDX-License-Identifier: ISC
const std = @import("std");
const winmd = @import("winmd");
const md = @import("md.zig");

pub const SigError = error{ Unsupported, Truncated, BadToken, OutOfMemory };

pub const Prim = enum {
    void_,
    boolean,
    char,
    i1,
    u1,
    i2,
    u2,
    i4,
    u4,
    i8,
    u8,
    r4,
    r8,
    intptr,
    uintptr,
    string,
    object,
    typedref,
};

pub const Named = struct {
    ns: []const u8,
    name: []const u8,
    kind: enum { typedef, typeref },
};

pub const ArrayInfo = struct {
    child: *Type,
    rank: u32,
    sizes: []u32,
};

pub const MethodSig = struct {
    has_this: bool = false,
    explicit_this: bool = false,
    cc: u8 = 0,
    vararg: bool = false,
    ret: *Type,
    params: []*Type,
};

pub const Type = union(enum) {
    prim: Prim,
    named: Named,
    ptr: *Type,
    byref: *Type,
    szarray: *Type,
    array: ArrayInfo,
    fnptr: MethodSig,
    cmod: struct { const_: bool, child: *Type },
};

pub const Cursor = struct {
    bytes: []const u8,
    pos: usize = 0,

    pub fn peek(self: *const Cursor) SigError!u8 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        return self.bytes[self.pos];
    }
    pub fn next(self: *Cursor) SigError!u8 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        const b = self.bytes[self.pos];
        self.pos += 1;
        return b;
    }
    pub fn uint(self: *Cursor) SigError!u32 {
        if (self.pos >= self.bytes.len) return error.Truncated;
        const first = self.bytes[self.pos];
        const len: usize = @intFromEnum(winmd.decodeSigUnsignedLen(first));
        if (self.pos + len > self.bytes.len) return error.Truncated;
        const v = winmd.decodeSigUnsigned(self.bytes[self.pos..]);
        self.pos += len;
        return @intCast(v);
    }
};

fn newType(arena: std.mem.Allocator, t: Type) !*Type {
    const p = try arena.create(Type);
    p.* = t;
    return p;
}

fn namedFromToken(arena: std.mem.Allocator, ctx: *const md.Context, token: u32) SigError!Named {
    _ = arena;
    const tag = token & 3;
    const rid = token >> 2;
    if (rid == 0) return error.BadToken;
    const idx = rid - 1;
    return switch (tag) {
        0 => blk: {
            if (idx >= ctx.tables.row_counts.TypeDef) return error.BadToken;
            const n = ctx.typeDefName(idx);
            break :blk .{ .ns = n.ns, .name = n.name, .kind = .typedef };
        },
        1 => blk: {
            if (idx >= ctx.tables.row_counts.TypeRef) return error.BadToken;
            const n = ctx.typeRefName(idx);
            break :blk .{ .ns = n.ns, .name = n.name, .kind = .typeref };
        },
        else => error.Unsupported, // TypeSpec (not present in Win32 metadata)
    };
}

fn decodeTypeInner(arena: std.mem.Allocator, ctx: *const md.Context, cur: *Cursor) SigError!*Type {
    const b = try cur.next();
    return switch (b) {
        0x01 => newType(arena, .{ .prim = .void_ }),
        0x02 => newType(arena, .{ .prim = .boolean }),
        0x03 => newType(arena, .{ .prim = .char }),
        0x04 => newType(arena, .{ .prim = .i1 }),
        0x05 => newType(arena, .{ .prim = .u1 }),
        0x06 => newType(arena, .{ .prim = .i2 }),
        0x07 => newType(arena, .{ .prim = .u2 }),
        0x08 => newType(arena, .{ .prim = .i4 }),
        0x09 => newType(arena, .{ .prim = .u4 }),
        0x0a => newType(arena, .{ .prim = .i8 }),
        0x0b => newType(arena, .{ .prim = .u8 }),
        0x0c => newType(arena, .{ .prim = .r4 }),
        0x0d => newType(arena, .{ .prim = .r8 }),
        0x0e => newType(arena, .{ .prim = .string }),
        0x16 => newType(arena, .{ .prim = .typedref }),
        0x18 => newType(arena, .{ .prim = .intptr }),
        0x19 => newType(arena, .{ .prim = .uintptr }),
        0x1c => newType(arena, .{ .prim = .object }),
        0x0f => blk: {
            const child = try decodeTypeInner(arena, ctx, cur);
            break :blk newType(arena, .{ .ptr = child });
        },
        0x10 => blk: {
            const child = try decodeTypeInner(arena, ctx, cur);
            break :blk newType(arena, .{ .byref = child });
        },
        0x1d => blk: {
            const child = try decodeTypeInner(arena, ctx, cur);
            break :blk newType(arena, .{ .szarray = child });
        },
        0x14 => blk: {
            const child = try decodeTypeInner(arena, ctx, cur);
            const rank = try cur.uint();
            const num_sizes = try cur.uint();
            const sizes = try arena.alloc(u32, num_sizes);
            for (sizes) |*s| s.* = try cur.uint();
            const num_lo = try cur.uint();
            var i: u32 = 0;
            while (i < num_lo) : (i += 1) _ = try cur.uint();
            break :blk newType(arena, .{ .array = .{ .child = child, .rank = rank, .sizes = sizes } });
        },
        0x11, 0x12 => blk: {
            const token = try cur.uint();
            const named = try namedFromToken(arena, ctx, token);
            break :blk newType(arena, .{ .named = named });
        },
        0x1b => blk: {
            const m = try decodeMethodFromCursor(arena, ctx, cur);
            break :blk newType(arena, .{ .fnptr = m });
        },
        0x1f, 0x20 => blk: {
            const token = try cur.uint();
            var is_const = false;
            // resolve modifier token name when possible (IsConst is what matters to us)
            if (token != 0) {
                const tag = token & 3;
                const rid = token >> 2;
                if (rid != 0) {
                    if (tag == 1 and rid - 1 < ctx.tables.row_counts.TypeRef) {
                        const n = ctx.typeRefName(rid - 1);
                        if (std.mem.eql(u8, n.name, "IsConst")) is_const = true;
                    } else if (tag == 0 and rid - 1 < ctx.tables.row_counts.TypeDef) {
                        const n = ctx.typeDefName(rid - 1);
                        if (std.mem.eql(u8, n.name, "IsConst")) is_const = true;
                    }
                }
            }
            const child = try decodeTypeInner(arena, ctx, cur);
            if (is_const) {
                break :blk newType(arena, .{ .cmod = .{ .const_ = true, .child = child } });
            }
            break :blk child;
        },
        0x45 => decodeTypeInner(arena, ctx, cur), // PINNED modifier: transparent
        else => error.Unsupported,
    };
}

fn decodeMethodFromCursor(arena: std.mem.Allocator, ctx: *const md.Context, cur: *Cursor) SigError!MethodSig {
    const header = try cur.next();
    const cc = header & 0x0f;
    var has_this = false;
    var explicit_this = false;
    var vararg = false;
    if (cc == 0x05) {
        vararg = true;
    }
    if (header & 0x10 != 0) _ = try cur.uint(); // generic param count
    if (header & 0x20 != 0) has_this = true;
    if (header & 0x40 != 0) explicit_this = true;
    const param_count = try cur.uint();
    const ret = try decodeTypeInner(arena, ctx, cur);
    const params = try arena.alloc(*Type, param_count);
    for (params) |*p| p.* = try decodeTypeInner(arena, ctx, cur);
    return .{ .has_this = has_this, .explicit_this = explicit_this, .cc = cc, .vararg = vararg, .ret = ret, .params = params };
}

/// Decode a field signature blob (`0x06 <type>`).
pub fn decodeField(arena: std.mem.Allocator, ctx: *const md.Context, blob: []const u8) SigError!*Type {
    var cur: Cursor = .{ .bytes = blob };
    const lead = try cur.next();
    if (lead != 0x06) return error.Unsupported;
    const t = try decodeTypeInner(arena, ctx, &cur);
    if (cur.pos != blob.len) return error.Unsupported;
    return t;
}

/// Decode a method signature blob (`MethodDefSig`).
pub fn decodeMethod(arena: std.mem.Allocator, ctx: *const md.Context, blob: []const u8) SigError!MethodSig {
    var cur: Cursor = .{ .bytes = blob };
    const m = try decodeMethodFromCursor(arena, ctx, &cur);
    if (cur.pos != blob.len) return error.Unsupported;
    return m;
}

/// Unwrap a leading const custom modifier, if present.
pub fn unwrapConst(t: *Type) struct { inner: *Type, const_: bool } {
    return switch (t.*) {
        .cmod => |c| .{ .inner = c.child, .const_ = c.const_ },
        else => .{ .inner = t, .const_ = false },
    };
}
