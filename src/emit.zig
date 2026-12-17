// SPDX-License-Identifier: ISC
const std = @import("std");
const winmd = @import("winmd");
const md = @import("md.zig");
const attr = @import("attr.zig");
const sig = @import("sig.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");
const lower = @import("lower.zig");
const zigtype = @import("zigtype.zig");

const spdx_header = "// SPDX-License-Identifier: ISC\n";

pub const Options = struct {
    out_dir: []const u8,
    metadata_version: []const u8,
    zig_version: []const u8,
    runtime_file: []const u8,
    template_dir: []const u8,
    inputs: []const []const u8 = &.{},
};

pub const Stats = struct {
    enums: u32 = 0,
    records: u32 = 0,
    coms: u32 = 0,
    delegates: u32 = 0,
    handles: u32 = 0,
    aliases: u32 = 0,
    functions: u32 = 0,
    constants: u32 = 0,
    arch_variants: u32 = 0,
    skipped_types: u32 = 0,
    collisions: u32 = 0,
    warnings: u32 = 0,
};

const EnumMember = struct { name: []const u8, value: i128 };
const EnumInfo = struct {
    tag: []const u8,
    bits: u32,
    signed: bool,
    members: []EnumMember,
    packed_flags: bool,
};

fn ww(buf: *std.ArrayList(u8), arena: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    buf.print(arena, fmt, args) catch @panic("oom");
}

fn indentStr(arena: std.mem.Allocator, depth: u32) []const u8 {
    return arena.dupe(u8, "        "[0 .. 4 * @min(depth, 8)]) catch @panic("oom");
}

fn signExtend(raw: u64, bits: u32) i64 {
    if (bits == 0) return 0;
    if (bits >= 64) return @bitCast(raw);
    const shift: u6 = @intCast(64 - bits);
    const v: i64 = @bitCast(raw << shift);
    return v >> shift;
}

fn primIntInfo(p: sig.Prim) ?struct { signed: bool, bits: u32 } {
    return switch (p) {
        .i1 => .{ .signed = true, .bits = 8 },
        .u1 => .{ .signed = false, .bits = 8 },
        .i2 => .{ .signed = true, .bits = 16 },
        .u2 => .{ .signed = false, .bits = 16 },
        .char => .{ .signed = false, .bits = 16 },
        .i4 => .{ .signed = true, .bits = 32 },
        .u4 => .{ .signed = false, .bits = 32 },
        .i8 => .{ .signed = true, .bits = 64 },
        .u8 => .{ .signed = false, .bits = 64 },
        else => null,
    };
}

fn unwrapCmod(t: *const sig.Type) *const sig.Type {
    var p = t;
    while (p.* == .cmod) p = p.cmod.child;
    return p;
}

fn naturalAlign(db: *const lower.Db, t_in: *const sig.Type, depth: u32) u32 {
    if (depth > 40) return 8;
    const t = unwrapCmod(t_in);
    switch (t.*) {
        .prim => |p| return switch (p) {
            .void_, .boolean, .i1, .u1 => 1,
            .char, .i2, .u2 => 2,
            .i4, .u4, .r4 => 4,
            .i8, .u8, .r8 => 8,
            .intptr, .uintptr, .string, .object, .typedref => 8,
        },
        .ptr, .byref, .szarray, .fnptr => return 8,
        .array => |a| return naturalAlign(db, a.child, depth + 1),
        .cmod => return naturalAlign(db, t.cmod.child, depth + 1),
        .named => |n| {
            if (overrides.redirect(n.ns, n.name)) |r| {
                if (r.kind != .native) return 8;
                const txt = r.text;
                if (std.mem.eql(u8, txt, "i32") or std.mem.eql(u8, txt, "zig.HRESULT") or
                    std.mem.eql(u8, txt, "zig.COLORREF") or std.mem.eql(u8, txt, "std.os.windows.NTSTATUS") or
                    std.mem.eql(u8, txt, "zig.Guid")) return 4;
                if (std.mem.eql(u8, txt, "u8")) return 1;
                if (std.mem.eql(u8, txt, "i16") or std.mem.eql(u8, txt, "u16")) return 2;
                return 8;
            }
            const cands = db.lookup(n.ns, n.name);
            if (cands.len == 0) return 8;
            const td = cands[0];
            return switch (db.kind[td]) {
                .enum_ => blk: {
                    const info = enumInfoFor(db, td) catch break :blk 4;
                    break :blk if (info.bits <= 8) @as(u32, 1) else if (info.bits <= 16) 2 else if (info.bits <= 32) 4 else 8;
                },
                .handle, .delegate, .com => 8,
                .typedef_alias => blk: {
                    const u = typedefUnderlying(db, td) orelse break :blk 8;
                    break :blk naturalAlign(db, u, depth + 1);
                },
                .record => recordAlign(db, td, depth + 1),
                .skip => 8,
            };
        },
    }
}

fn recordAlign(db: *const lower.Db, td: u32, depth: u32) u32 {
    var max_align: u32 = 1;
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const ctx = db.ctxOf(.Field, fi);
        const f = db.rowAt(.Field, fi);
        if (f.attributes.literal or f.attributes.static) continue;
        const t = sig.decodeField(db.arena, ctx, ctx.blob(f.signature)) catch continue;
        const a = naturalAlign(db, t, depth + 1);
        if (a > max_align) max_align = a;
    }
    if (db.pack_map.get(td)) |pack| {
        if (pack >= 1 and pack < max_align) max_align = pack;
    }
    return max_align;
}

fn typedefUnderlying(db: *const lower.Db, td: u32) ?*sig.Type {
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const ctx = db.ctxOf(.Field, fi);
        const f = db.rowAt(.Field, fi);
        if (f.attributes.literal or f.attributes.static) continue;
        return sig.decodeField(db.arena, ctx, ctx.blob(f.signature)) catch null;
    }
    return null;
}

fn enumInfoFor(db: *const lower.Db, td: u32) !StructEnumInfo {
    const arena = db.arena;
    var bits: u32 = 32;
    var signed = true;
    var has_value_field = false;
    const fr = db.fieldsOf(td);
    var members: std.ArrayList(EnumMember) = .empty;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const ctx = db.ctxOf(.Field, fi);
        const f = db.rowAt(.Field, fi);
        const fname = ctx.str(f.name);
        if (std.mem.eql(u8, fname, "value__") and !f.attributes.literal) {
            const t = sig.decodeField(arena, ctx, ctx.blob(f.signature)) catch continue;
            const u = unwrapCmod(t);
            if (u.* == .prim) {
                if (primIntInfo(u.prim)) |ii| {
                    bits = ii.bits;
                    signed = ii.signed;
                    has_value_field = true;
                }
            }
            continue;
        }
        if (!f.attributes.literal) continue;
        if (std.mem.eql(u8, fname, "value__")) continue;
        const cidx = db.const_map.get(md.parentKey(@intCast(0), fi)) orelse continue;
        const cctx = db.ctxOf(.Constant, cidx);
        const c = db.rowAt(.Constant, cidx);
        const vb = cctx.blob(c.value);
        const raw = lower.readConstUnsigned(vb);
        const nbits: u32 = if (vb.len > 0) @intCast(vb.len * 8) else bits;
        const val: i128 = if (signed) @as(i128, signExtend(raw, nbits)) else @as(i128, raw);
        try members.append(arena, .{ .name = fname, .value = val });
    }
    const is_flags = db.attrs.has(.TypeDef, td, "Flags");
    var packed_flags = is_flags and members.items.len > 0 and members.items.len <= bits;
    if (packed_flags) {
        var used: u128 = 0;
        for (members.items) |m| {
            if (m.value <= 0) {
                packed_flags = false;
                break;
            }
            const uv: u128 = @intCast(m.value);
            if (uv >= (@as(u128, 1) << @intCast(bits)) or uv == 0) {
                packed_flags = false;
                break;
            }
            if ((uv & (uv - 1)) != 0) {
                packed_flags = false;
                break;
            }
            const bit: u7 = @intCast(@ctz(uv));
            if (bits >= 128 and bit >= 128) {
                packed_flags = false;
                break;
            }
            if (@as(u128, 1) << bit & used != 0) {
                packed_flags = false;
                break;
            }
            used |= @as(u128, 1) << bit;
        }
    }
    return .{ .bits = bits, .signed = signed, .members = members.items, .packed_flags = packed_flags, .has_value_field = has_value_field };
}

const StructEnumInfo = struct {
    bits: u32,
    signed: bool,
    members: []EnumMember,
    packed_flags: bool,
    has_value_field: bool,
};
const EnumInfoAlias = StructEnumInfo;

// ---------------------------------------------------------------------------
// Type rendering
// ---------------------------------------------------------------------------

fn archSuffix(arena: std.mem.Allocator, bits: u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (bits & lower.ARCH_X86 != 0) out.appendSlice(arena, "x86") catch @panic("oom");
    if (bits & lower.ARCH_X64 != 0) {
        if (out.items.len > 0) out.append(arena, '_') catch @panic("oom");
        out.appendSlice(arena, "x64") catch @panic("oom");
    }
    if (bits & lower.ARCH_ARM64 != 0) {
        if (out.items.len > 0) out.append(arena, '_') catch @panic("oom");
        out.appendSlice(arena, "arm64") catch @panic("oom");
    }
    return out.items;
}

fn zigExprLit(arena: std.mem.Allocator, v: i128) []const u8 {
    return std.fmt.allocPrint(arena, "{d}", .{v}) catch @panic("oom");
}

fn enumTag(arena: std.mem.Allocator, bits: u32, signed: bool) []const u8 {
    _ = arena;
    if (signed) return switch (bits) {
        8 => "i8",
        16 => "i16",
        32 => "i32",
        else => "i64",
    };
    return switch (bits) {
        8 => "u8",
        16 => "u16",
        32 => "u32",
        else => "u64",
    };
}

fn emitEnum(db: *const lower.Db, td: u32, prefix: []const u8, name: []const u8, indent: []const u8, buf: *std.ArrayList(u8), stats: *Stats) void {
    const arena = db.arena;
    const info = enumInfoFor(db, td) catch {
        ww(buf, arena, "{s}{s}{s} = u32;\n", .{ indent, prefix, name });
        return;
    };
    stats.enums += 1;
    if (info.packed_flags) {
        ww(buf, arena, "{s}{s}{s} = packed struct(u{d}) {{\n", .{ indent, prefix, name, info.bits });
        var bit: u32 = 0;
        while (bit < info.bits) {
            var found: ?EnumMember = null;
            for (info.members) |m| {
                if (m.value > 0 and @as(u128, @intCast(m.value)) == (@as(u128, 1) << @intCast(bit))) {
                    found = m;
                    break;
                }
            }
            if (found) |m| {
                ww(buf, arena, "{s}    {s}: u1 = 0,\n", .{ indent, naming.ident(arena, m.name) });
                bit += 1;
            } else {
                var run: u32 = 0;
                while (bit + run < info.bits) : (run += 1) {
                    const nb = bit + run;
                    var occupied = false;
                    for (info.members) |m| {
                        if (m.value > 0 and @as(u128, @intCast(m.value)) == (@as(u128, 1) << @intCast(nb))) {
                            occupied = true;
                            break;
                        }
                    }
                    if (occupied) break;
                }
                ww(buf, arena, "{s}    _{d}: u{d} = 0,\n", .{ indent, bit, run });
                bit += run;
            }
        }
        ww(buf, arena, "{s}}};\n", .{indent});
        return;
    }
    ww(buf, arena, "{s}{s}{s} = enum({s}) {{\n", .{ indent, prefix, name, enumTag(arena, info.bits, info.signed) });
    var first_by_val: std.AutoHashMapUnmanaged(i128, []const u8) = .{};
    var dup_lines: std.ArrayList([]const u8) = .empty;
    for (info.members) |m| {
        if (first_by_val.get(m.value)) |first| {
            dup_lines.append(arena, std.fmt.allocPrint(arena, "{s}    pub const {s} = @This().{s};\n", .{ indent, naming.ident(arena, m.name), naming.ident(arena, first) }) catch @panic("oom")) catch @panic("oom");
            continue;
        }
        first_by_val.put(arena, m.value, m.name) catch @panic("oom");
        ww(buf, arena, "{s}    {s} = {d},\n", .{ indent, naming.ident(arena, m.name), m.value });
    }
    for (dup_lines.items) |line| buf.appendSlice(arena, line) catch @panic("oom");
    ww(buf, arena, "{s}}};\n", .{indent});
}

fn emitTypeBody(
    r: *zigtype.Renderer,
    db: *lower.Db,
    td: u32,
    prefix: []const u8,
    name: []const u8,
    indent: []const u8,
    buf: *std.ArrayList(u8),
    stats: *Stats,
) void {
    const arena = db.arena;
    switch (db.kind[td]) {
        .skip => {},
        .enum_ => emitEnum(db, td, prefix, name, indent, buf, stats),
        .handle => {
            stats.handles += 1;
            ww(buf, arena, "{s}{s}{s} = *opaque {{}};\n", .{ indent, prefix, name });
        },
        .typedef_alias => {
            stats.aliases += 1;
            const u = typedefUnderlying(db, td) orelse {
                ww(buf, arena, "{s}{s}{s} = ?*anyopaque;\n", .{ indent, prefix, name });
                return;
            };
            const text = r.render(u, false, false);
            ww(buf, arena, "{s}{s}{s} = {s};\n", .{ indent, prefix, name, text });
        },
        .delegate => emitDelegate(r, db, td, prefix, name, indent, buf, stats),
        .com => emitCom(r, db, td, name, indent, buf, stats),
        .record => emitRecord(r, db, td, prefix, name, indent, buf, stats),
    }
}

fn emitRecord(
    r: *zigtype.Renderer,
    db: *lower.Db,
    td: u32,
    prefix: []const u8,
    name: []const u8,
    indent: []const u8,
    buf: *std.ArrayList(u8),
    stats: *Stats,
) void {
    const arena = db.arena;
    const ctx = db.ctxOf(.TypeDef, td);
    stats.records += 1;
    const row = db.rowAt(.TypeDef, td);
    var is_union = row.attributes.layout == .explicit;
    const fr = db.fieldsOf(td);
    var field_count: u32 = 0;
    {
        var fi0 = fr.start;
        while (fi0 < fr.limit) : (fi0 += 1) {
            if (db.field_offsets.contains(fi0)) {
                is_union = true;
            }
            const f0 = db.rowAt(.Field, fi0);
            if (!(f0.attributes.literal or f0.attributes.static)) field_count += 1;
        }
    }
    const kids = db.children[td];
    ww(buf, arena, "{s}{s}{s} = extern {s} {{\n", .{ indent, prefix, name, if (is_union) "union" else "struct" });

    const deep = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch @panic("oom");
    for (kids) |kid| {
        const kname = naming.ident(arena, overrides.typeRename(db.emit_name[kid]));
        emitTypeBody(r, db, kid, "pub const ", kname, deep, buf, stats);
    }

    const pack: u32 = db.pack_map.get(td) orelse 0;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if (f.attributes.literal or f.attributes.static) continue;
        const fname = naming.ident(arena, ctx.str(f.name));
        const t = sig.decodeField(arena, ctx, ctx.blob(f.signature)) catch {
            stats.warnings += 1;
            if (stats.warnings <= 40) db.diag.print(arena, "warning: cannot decode field {s}.{s} (sig {x})\n", .{ db.full[td], ctx.str(f.name), ctx.blob(f.signature) }) catch {};
            ww(buf, arena, "{s}    {s}: u8,\n", .{ indent, fname });
            continue;
        };
        const fconst = db.attrs.has(.Field, fi, "Const");
        const text = r.render(t, fconst, false);
        if (pack == 1 or pack == 2 or pack == 4) {
            const nat = naturalAlign(db, t, 0);
            if (pack < nat) {
                ww(buf, arena, "{s}    {s}: {s} align({d}),\n", .{ indent, fname, text, pack });
                continue;
            }
        }
        ww(buf, arena, "{s}    {s}: {s},\n", .{ indent, fname, text });
    }
    if (field_count == 0 and kids.len == 0) {
        ww(buf, arena, "{s}    _placeholder: u8,\n", .{indent});
    }
    ww(buf, arena, "{s}}};\n", .{indent});
}

fn r_join_removed_dummy() void {
    _ = @as([]const u8, "");
}

fn emitDelegate(
    r: *zigtype.Renderer,
    db: *lower.Db,
    td: u32,
    prefix: []const u8,
    name: []const u8,
    indent: []const u8,
    buf: *std.ArrayList(u8),
    stats: *Stats,
) void {
    const arena = db.arena;
    const ctx = db.ctxOf(.TypeDef, td);
    stats.delegates += 1;
    var cc: []const u8 = ".winapi";
    if (db.attrs.find(.TypeDef, td, "UnmanagedFunctionPointer")) |a| {
        if (a.fixed.len > 0) cc = overrides.callconvFromUnmanagedAttr(a.fixed[0].asUint());
    }
    const mr = db.methodsOf(td);
    var invoke_idx: ?u32 = null;
    var mi = mr.start;
    while (mi < mr.limit) : (mi += 1) {
        const m = db.rowAt(.MethodDef, mi);
        if (std.mem.eql(u8, ctx.str(m.name), "Invoke")) {
            invoke_idx = @intCast(mi);
            break;
        }
    }
    const idx = invoke_idx orelse {
        ww(buf, arena, "{s}{s}{s} = *const fn() callconv(.winapi) void;\n", .{ indent, prefix, name });
        stats.warnings += 1;
        return;
    };
    const m = db.rowAt(.MethodDef, idx);
    const ms = sig.decodeMethod(arena, ctx, ctx.blob(m.signature)) catch {
        ww(buf, arena, "{s}{s}{s} = *const fn() callconv(.winapi) void;\n", .{ indent, prefix, name });
        stats.warnings += 1;
        return;
    };
    if (ms.vararg) cc = ".c";
    // param rows by sequence
    const pr = db.paramsOf(idx);
    var out: std.ArrayList(u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .{};
    for (ms.params, 0..) |pt, i| {
        if (i > 0) out.appendSlice(arena, ", ") catch @panic("oom");
        const seq: u32 = @intCast(i + 1);
        var pname: []const u8 = "";
        var is_const = false;
        var pi = pr.start;
        while (pi < pr.limit) : (pi += 1) {
            const prow = db.rowAt(.Param, pi);
            if (prow.sequence == seq) {
                pname = ctx.str(prow.name);
                is_const = db.attrs.has(.Param, pi, "Const");
                break;
            }
        }
        const fixed_name = uniqueParamName(arena, pname, seq, &used, null, r.avoid);
        const text = r.render(pt, is_const, false);
        out.print(arena, "{s}: {s}", .{ fixed_name, text }) catch @panic("oom");
    }
    const ret = r.render(ms.ret, false, false);
    if (ms.vararg) {
        if (ms.params.len > 0) out.appendSlice(arena, ", ...") catch @panic("oom") else out.appendSlice(arena, "...") catch @panic("oom");
    }
    ww(buf, arena, "{s}{s}{s} = *const fn({s}) callconv({s}) {s};\n", .{ indent, prefix, name, out.items, cc, ret });
}

fn uniqueParamName(arena: std.mem.Allocator, raw: []const u8, seq: u32, used: *std.StringHashMapUnmanaged(void), avoid: ?[]const u8, avoid_names: ?*const std.StringHashMapUnmanaged(void)) []const u8 {
    var base: []const u8 = raw;
    if (base.len == 0 or !naming.isPlainIdent(base)) {
        base = std.fmt.allocPrint(arena, "arg{d}", .{seq - 1}) catch @panic("oom");
    }
    if (std.mem.eql(u8, base, "self")) base = "self_arg";
    if (avoid) |av| {
        if (std.mem.eql(u8, base, av)) base = std.fmt.allocPrint(arena, "{s}_arg", .{base}) catch @panic("oom");
    }
    if (avoid_names) |av| {
        if (av.contains(base)) base = std.fmt.allocPrint(arena, "{s}_arg", .{base}) catch @panic("oom");
    }
    var candidate = base;
    var n: u32 = 1;
    while (used.contains(candidate) or (avoid_names != null and avoid_names.?.contains(candidate))) : (n += 1) {
        candidate = std.fmt.allocPrint(arena, "{s}_{d}", .{ base, n }) catch @panic("oom");
    }
    used.put(arena, candidate, {}) catch @panic("oom");
    return naming.ident(arena, candidate);
}

fn guidString(arena: std.mem.Allocator, fixed: []const attr.Value) []const u8 {
    const d1: u32 = @truncate(fixed[0].asUint());
    const d2: u16 = @truncate(fixed[1].asUint());
    const d3: u16 = @truncate(fixed[2].asUint());
    var b: [8]u8 = undefined;
    for (0..8) |i| b[i] = @truncate(fixed[3 + i].asUint());
    return std.fmt.allocPrint(arena, "{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ d1, d2, d3, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7] }) catch @panic("oom");
}

fn guidStringFromBytes(arena: std.mem.Allocator, bytes: []const u8) ?[]const u8 {
    if (bytes.len < 16) return null;
    const d1 = std.mem.readInt(u32, bytes[0..4], .little);
    const d2 = std.mem.readInt(u16, bytes[4..6], .little);
    const d3 = std.mem.readInt(u16, bytes[6..8], .little);
    return std.fmt.allocPrint(arena, "{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ d1, d2, d3, bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15] }) catch @panic("oom");
}

const ComMethod = struct {
    name: []const u8,
    idx: u32,
};

fn emitCom(
    r: *zigtype.Renderer,
    db: *lower.Db,
    td: u32,
    name: []const u8,
    indent: []const u8,
    buf: *std.ArrayList(u8),
    stats: *Stats,
) void {
    const arena = db.arena;
    const ctx = db.ctxOf(.TypeDef, td);
    stats.coms += 1;
    const inner = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch @panic("oom");

    // IID
    if (db.attrs.find(.TypeDef, td, "Guid")) |ga| {
        if (ga.fixed.len >= 11) {
            r.uses_runtime = true;
            const g = guidString(arena, ga.fixed);
            const base_name = if (std.mem.startsWith(u8, name, "@\"")) name[2 .. name.len - 1] else name;
            ww(buf, arena, "{s}const IID_{s}_Value = zig.Guid.initString(\"{s}\");\n", .{ indent, base_name, g });
            ww(buf, arena, "{s}pub const IID_{s} = &IID_{s}_Value;\n", .{ indent, base_name, base_name });
        }
    }

    var zig_method_names: std.AutoHashMapUnmanaged(u32, []const u8) = .{};
    {
        var used_m: std.StringHashMapUnmanaged(void) = .{};
        const mr0 = db.methodsOf(td);
        var mi0 = mr0.start;
        while (mi0 < mr0.limit) : (mi0 += 1) {
            const m0 = db.rowAt(.MethodDef, mi0);
            const raw0 = ctx.str(m0.name);
            if (raw0.len == 0 or raw0[0] == '.') continue;
            var cand: []const u8 = raw0;
            var n: u32 = 2;
            while (used_m.contains(cand)) : (n += 1) cand = std.fmt.allocPrint(arena, "{s}_{d}", .{ raw0, n }) catch @panic("oom");
            used_m.put(arena, cand, {}) catch @panic("oom");
            zig_method_names.put(arena, @intCast(mi0), naming.ident(arena, cand)) catch @panic("oom");
        }
    }

    ww(buf, arena, "{s}pub const {s} = extern union {{\n", .{ indent, name });
    ww(buf, arena, "{s}pub const VTable = extern struct {{\n", .{inner});

    var base_decl: ?[]const u8 = null;
    if (db.iface_base.get(td)) |bn| {
        const base_ref = r.namedRef(bn.ns, bn.name);
        base_decl = base_ref;
        ww(buf, arena, "{s}    base: {s}.VTable,\n", .{ inner, base_ref });
    }

    const mr = db.methodsOf(td);
    var mi = mr.start;
    while (mi < mr.limit) : (mi += 1) {
        const m = db.rowAt(.MethodDef, mi);
        const mname_raw = ctx.str(m.name);
        if (mname_raw.len == 0 or mname_raw[0] == '.') continue;
        const ms = sig.decodeMethod(arena, ctx, ctx.blob(m.signature)) catch {
            stats.warnings += 1;
            continue;
        };
        const mname = zig_method_names.get(@intCast(mi)) orelse continue;
        ww(buf, arena, "{s}    {s}: *const fn(*const {s}", .{ inner, mname, name });
        const pr = db.paramsOf(@intCast(mi));
        var i: usize = 0;
        while (i < ms.params.len) : (i += 1) {
            const seq: u32 = @intCast(i + 1);
            var is_const = false;
            var pi = pr.start;
            while (pi < pr.limit) : (pi += 1) {
                const prow = db.rowAt(.Param, pi);
                if (prow.sequence == seq) {
                    is_const = db.attrs.has(.Param, pi, "Const");
                    break;
                }
            }
            ww(buf, arena, ", {s}", .{r.render(ms.params[i], is_const, false)});
        }
        const ret = r.render(ms.ret, false, false);
        ww(buf, arena, ") callconv(.winapi) {s},\n", .{ret});
    }
    if (base_decl == null and mr.count() == 0) {
        ww(buf, arena, "{s}    _placeholder: u8,\n", .{inner});
    }
    ww(buf, arena, "{s}}};\n", .{inner});
    ww(buf, arena, "{s}vtable: *const VTable,\n", .{inner});

    // wrappers
    var com_avoid: std.StringHashMapUnmanaged(void) = .{};
    if (r.avoid) |av| {
        var ait = av.keyIterator();
        while (ait.next()) |k| com_avoid.put(arena, k.*, {}) catch @panic("oom");
    }
    {
        var mi2 = mr.start;
        while (mi2 < mr.limit) : (mi2 += 1) {
            const raw2 = ctx.str(db.rowAt(.MethodDef, mi2).name);
            if (raw2.len > 0) com_avoid.put(arena, raw2, {}) catch @panic("oom");
        }
    }
    mi = mr.start;
    while (mi < mr.limit) : (mi += 1) {
        const m = db.rowAt(.MethodDef, mi);
        const mname_raw = ctx.str(m.name);
        if (mname_raw.len == 0 or mname_raw[0] == '.') continue;
        const ms = sig.decodeMethod(arena, ctx, ctx.blob(m.signature)) catch continue;
        const mname = zig_method_names.get(@intCast(mi)) orelse continue;
        const pr = db.paramsOf(@intCast(mi));
        var params: std.ArrayList(u8) = .empty;
        var args: std.ArrayList(u8) = .empty;
        var used: std.StringHashMapUnmanaged(void) = .{};
        var i: usize = 0;
        while (i < ms.params.len) : (i += 1) {
            const seq: u32 = @intCast(i + 1);
            var pname: []const u8 = "";
            var is_const = false;
            var pi = pr.start;
            while (pi < pr.limit) : (pi += 1) {
                const prow = db.rowAt(.Param, pi);
                if (prow.sequence == seq) {
                    pname = ctx.str(prow.name);
                    is_const = db.attrs.has(.Param, pi, "Const");
                    break;
                }
            }
            const fixed_name = uniqueParamName(arena, pname, seq, &used, mname_raw, &com_avoid);
            const text = r.render(ms.params[i], is_const, false);
            params.print(arena, ", {s}: {s}", .{ fixed_name, text }) catch @panic("oom");
            args.print(arena, ", {s}", .{fixed_name}) catch @panic("oom");
        }
        const ret = r.render(ms.ret, false, false);
        ww(buf, arena, "{s}pub fn {s}(self: *const {s}{s}) callconv(.@\"inline\") {s} {{\n", .{ inner, mname, name, params.items, ret });
        ww(buf, arena, "{s}    return self.vtable.{s}(self{s});\n", .{ inner, mname, args.items });
        ww(buf, arena, "{s}}}\n", .{inner});
    }

    ww(buf, arena, "{s}}};\n", .{indent});
}

// ---------------------------------------------------------------------------
// Functions
// ---------------------------------------------------------------------------

fn emitFunction(r: *zigtype.Renderer, db: *lower.Db, mi: u32, buf: *std.ArrayList(u8), stats: *Stats, decl_name: []const u8, prefix: []const u8) void {
    const arena = db.arena;
    const ctx = db.ctxOf(.MethodDef, mi);
    const m = db.rowAt(.MethodDef, mi);
    const mname_raw = ctx.str(m.name);
    const im_idx = db.impl_map.get(mi) orelse return;
    const imctx = db.ctxOf(.ImplMap, im_idx);
    const im = db.rowAt(.ImplMap, im_idx);
    const ms = sig.decodeMethod(arena, ctx, ctx.blob(m.signature)) catch {
        stats.warnings += 1;
        db.diag.print(arena, "warning: cannot decode method {s} (sig {x})\n", .{ mname_raw, ctx.blob(m.signature) }) catch {};
        return;
    };
    const module_name = if (im.import_scope.asIndex()) |si| imctx.str(imctx.tables.row(.ModuleRef, @intCast(si)).name) else "";
    const lib = libName(arena, module_name);
    const entry = imctx.str(im.import_name);
    var cc = overrides.callconvFromImplMap(@intFromEnum(im.flags.call_conv));
    // x86 stdcall cannot carry a variable argument list. `.c` maps to cdecl on
    // x86 and to the native ABI on x86_64/aarch64, so it is correct everywhere.
    if (ms.vararg) cc = ".c";
    const mname = naming.ident(arena, decl_name);

    const pr = db.paramsOf(mi);
    var params: std.ArrayList(u8) = .empty;
    var types_only: std.ArrayList(u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .{};
    var i: usize = 0;
    while (i < ms.params.len) : (i += 1) {
        const seq: u32 = @intCast(i + 1);
        var pname: []const u8 = "";
        var is_const = false;
        var pi = pr.start;
        while (pi < pr.limit) : (pi += 1) {
            const prow = db.rowAt(.Param, pi);
            if (prow.sequence == seq) {
                pname = ctx.str(prow.name);
                is_const = db.attrs.has(.Param, pi, "Const");
                break;
            }
        }
        const text = r.render(ms.params[i], is_const, false);
        if (i > 0) {
            types_only.appendSlice(arena, ", ") catch @panic("oom");
        }
        types_only.appendSlice(arena, text) catch @panic("oom");
        if (ms.vararg and i + 1 == ms.params.len) {
            // handled below
        }
        const fixed_name = uniqueParamName(arena, pname, seq, &used, mname_raw, r.avoid);
        params.print(arena, "{s}: {s}", .{ fixed_name, text }) catch @panic("oom");
        if (i + 1 < ms.params.len) params.appendSlice(arena, ", ") catch @panic("oom");
    }
    if (ms.vararg) {
        if (ms.params.len > 0) {
            params.appendSlice(arena, ", ...") catch @panic("oom");
            types_only.appendSlice(arena, ", ...") catch @panic("oom");
        } else {
            params.appendSlice(arena, "...") catch @panic("oom");
        }
    }
    const ret = r.render(ms.ret, false, false);
    stats.functions += 1;
    if (std.mem.eql(u8, entry, decl_name)) {
        ww(buf, arena, "{s}extern \"{s}\" fn {s}({s}) callconv({s}) {s};\n", .{ prefix, lib, mname, params.items, cc, ret });
    } else {
        ww(buf, arena, "{s}const {s} = @extern(*const fn({s}) callconv({s}) {s}, .{{ .name = \"{s}\", .library_name = \"{s}\" }});\n", .{ prefix, mname, types_only.items, cc, ret, entry, lib });
    }
}

fn libName(arena: std.mem.Allocator, module_name: []const u8) []const u8 {
    var name = module_name;
    if (name.len > 4 and std.ascii.eqlIgnoreCase(name[name.len - 4 ..], ".dll")) name = name[0 .. name.len - 4];
    var out: std.ArrayList(u8) = .empty;
    for (name) |c| out.append(arena, std.ascii.toLower(c)) catch @panic("oom");
    return out.items;
}

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const ConstLine = struct { name: []const u8, raw_name: []const u8, key: []const u8, code: []const u8 };

fn renderConstantLine(r: *zigtype.Renderer, db: *lower.Db, fi: u32, field_sig_t: *const sig.Type, name_override: ?[]const u8) ?ConstLine {
    const arena = db.arena;
    const ctx = db.ctxOf(.Field, fi);
    const f = db.rowAt(.Field, fi);
    const raw_name = ctx.str(f.name);
    if (raw_name.len == 0) return null;
    const cidx = db.const_map.get(md.parentKey(@intCast(0), fi)) orelse return null;
    const cctx = db.ctxOf(.Constant, cidx);
    const c = db.rowAt(.Constant, cidx);
    const vb = cctx.blob(c.value);
    const key = name_override orelse raw_name;
    const name = naming.ident(arena, key);
    const t = unwrapCmod(field_sig_t);
    var code: []const u8 = undefined;

    if (t.* == .named) {
        const n = t.named;
        if (overrides.redirect(n.ns, n.name)) |reg| {
            if (std.mem.eql(u8, reg.text, "zig.Guid")) {
                r.uses_runtime = true;
                const gs = guidStringFromBytes(arena, vb) orelse return null;
                code = std.fmt.allocPrint(arena, "pub const {s} = zig.Guid.initString(\"{s}\");\n", .{ name, gs }) catch @panic("oom");
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
            }
            if (reg.kind != .native) {
                // String-pointer typed constant whose value is an integer (e.g. MAKEINTRESOURCE casts).
                r.uses_runtime = true;
                const ty: []const u8 = if (reg.kind == .string_u8) "[*:0]align(1) const u8" else "[*:0]align(1) const u16";
                const raw = lower.readConstUnsigned(vb);
                if (raw == 0) {
                    code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ty }) catch @panic("oom");
                } else {
                    const sv: i64 = signExtend(raw, @intCast(@max(vb.len, 1) * 8));
                    code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ty, sv }) catch @panic("oom");
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
            }
            if (std.mem.startsWith(u8, reg.text, "zig.")) r.uses_runtime = true;
            if (reg.optional) {
                // Pointer-like typedef constant (HANDLE, BSTR, ...): integer cast to pointer.
                r.uses_runtime = true;
                const raw = lower.readConstUnsigned(vb);
                const sv: i64 = signExtend(raw, @intCast(@max(vb.len, 1) * 8));
                if (raw == 0) {
                    code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, reg.text }) catch @panic("oom");
                } else {
                    code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, reg.text, sv }) catch @panic("oom");
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
            }
            const signed = std.mem.eql(u8, reg.text, "i32") or std.mem.eql(u8, reg.text, "i16") or std.mem.eql(u8, reg.text, "isize") or std.mem.eql(u8, reg.text, "zig.HRESULT");
            const raw = lower.readConstUnsigned(vb);
            const lit: i128 = if (signed) @as(i128, signExtend(raw, @intCast(vb.len * 8))) else @as(i128, raw);
            if (std.mem.eql(u8, reg.text, "std.os.windows.NTSTATUS")) {
                code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, reg.text, lit }) catch @panic("oom");
            } else {
                code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, reg.text, lit }) catch @panic("oom");
            }
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
        // enum-typed constant?
        const cands = db.lookup(n.ns, n.name);
        for (cands) |td| {
            if (db.kind[td] != .enum_) continue;
            const info = enumInfoFor(db, td) catch continue;
            const raw = lower.readConstUnsigned(vb);
            const val: i128 = if (info.signed) @as(i128, signExtend(raw, @intCast(vb.len * 8))) else @as(i128, raw);
            const enum_zig = naming.ident(arena, overrides.typeRename(db.short[td]));
            const eq = r.namedRef(db.ns[td], db.short[td]);
            var member_name: ?[]const u8 = null;
            for (info.members) |m| {
                if (m.value == val) {
                    if (std.mem.eql(u8, m.name, raw_name)) {
                        member_name = m.name;
                        break;
                    }
                    if (member_name == null) member_name = m.name;
                }
            }
            _ = enum_zig;
            if (member_name) |mn| {
                code = std.fmt.allocPrint(arena, "pub const {s} = {s}.{s};\n", .{ name, eq, naming.ident(arena, mn) }) catch @panic("oom");
            } else {
                code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, eq, val }) catch @panic("oom");
            }
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
        // typedef alias to integer, or a handle constant?
        if (cands.len > 0) {
            const td = cands[0];
            if (db.kind[td] == .handle) {
                r.uses_runtime = true;
                const ht = r.namedRef(n.ns, n.name);
                const raw = lower.readConstUnsigned(vb);
                const sv: i64 = signExtend(raw, @intCast(@max(vb.len, 1) * 8));
                if (raw == 0) {
                    code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ht }) catch @panic("oom");
                } else {
                    code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ht, sv }) catch @panic("oom");
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
            }
            if (db.kind[td] == .typedef_alias) {
                if (typedefUnderlying(db, td)) |u| {
                    const uu = unwrapCmod(u);
                    if (uu.* == .prim) {
                        if (primIntInfo(uu.prim)) |ii| {
                            const raw = lower.readConstUnsigned(vb);
                            const lit: i128 = if (ii.signed) signExtend(raw, @intCast(vb.len * 8)) else raw;
                            const tt = r.namedRef(n.ns, n.name);
                            code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch @panic("oom");
                            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
                        }
                    }
                }
            }
        }
        statsConstWarn(db, raw_name, n.name);
        return null;
    }
    if (t.* == .prim) {
        if (primIntInfo(t.prim)) |ii| {
            const raw = lower.readConstUnsigned(vb);
            const lit: i128 = if (ii.signed) signExtend(raw, @intCast(vb.len * 8)) else raw;
            const tt = r.render(field_sig_t, false, false);
            code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch @panic("oom");
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
        if (t.prim == .boolean) {
            const raw = lower.readConstUnsigned(vb);
            code = std.fmt.allocPrint(arena, "pub const {s}: bool = {s};\n", .{ name, if (raw != 0) "true" else "false" }) catch @panic("oom");
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
        if (t.prim == .string) {
            const lit = wideBlobToZigString(arena, vb);
            code = std.fmt.allocPrint(arena, "pub const {s} = {s};\n", .{ name, lit }) catch @panic("oom");
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
        if (t.prim == .r4 or t.prim == .r8) {
            const raw = lower.readConstUnsigned(vb);
            if (t.prim == .r4) {
                code = std.fmt.allocPrint(arena, "pub const {s}: f32 = @bitCast(@as(u32, 0x{x}));\n", .{ name, @as(u32, @truncate(raw)) }) catch @panic("oom");
            } else {
                code = std.fmt.allocPrint(arena, "pub const {s}: f64 = @bitCast(@as(u64, 0x{x}));\n", .{ name, raw }) catch @panic("oom");
            }
            return .{ .name = name, .raw_name = raw_name, .key = key, .code = code };
        }
    }
    const msg = std.fmt.allocPrint(arena, "ns={s} unhandled type tag={s} sig={x}", .{ r.cur_ns, @tagName(t.*), ctx.blob(f.signature) }) catch "unhandled type";
    statsConstWarn(db, raw_name, msg);
    return null;
}

/// ECMA-335 string constants are UTF-16LE; render them as a Zig UTF-8 string literal
/// (same choice as the community zigwin32 bindings).
fn wideBlobToZigString(arena: std.mem.Allocator, blob: []const u8) []const u8 {
    var utf8: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i + 1 < blob.len) {
        const u = std.mem.readInt(u16, blob[i..][0..2], .little);
        i += 2;
        var cp: u21 = u;
        if (u >= 0xD800 and u < 0xDC00 and i + 1 < blob.len) {
            const lo = std.mem.readInt(u16, blob[i..][0..2], .little);
            if (lo >= 0xDC00 and lo < 0xE000) {
                i += 2;
                cp = 0x10000 + ((@as(u21, u - 0xD800)) << 10) + (lo - 0xDC00);
            }
        }
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch continue;
        utf8.appendSlice(arena, buf[0..n]) catch @panic("oom");
    }
    while (utf8.items.len > 0 and utf8.items[utf8.items.len - 1] == 0) _ = utf8.pop();
    var out: std.ArrayList(u8) = .empty;
    out.append(arena, '"') catch @panic("oom");
    for (utf8.items) |c| {
        switch (c) {
            '"' => out.appendSlice(arena, "\\\"") catch @panic("oom"),
            '\\' => out.appendSlice(arena, "\\\\") catch @panic("oom"),
            '\n' => out.appendSlice(arena, "\\n") catch @panic("oom"),
            '\r' => out.appendSlice(arena, "\\r") catch @panic("oom"),
            '\t' => out.appendSlice(arena, "\\t") catch @panic("oom"),
            else => {
                if (c < 0x20 or c == 0x7f) {
                    out.print(arena, "\\x{x:0>2}", .{c}) catch @panic("oom");
                } else {
                    out.append(arena, c) catch @panic("oom");
                }
            },
        }
    }
    out.append(arena, '"') catch @panic("oom");
    return out.items;
}

fn statsConstWarn(db: *lower.Db, raw_name: []const u8, what: []const u8) void {
    db.diag.print(db.arena, "warning: skipped constant {s}: {s}\n", .{ raw_name, what }) catch {};
}

fn constLess(_: void, a: ConstLine, b: ConstLine) bool {
    return std.mem.lessThan(u8, a.raw_name, b.raw_name);
}

// ---------------------------------------------------------------------------
// File emission
// ---------------------------------------------------------------------------

const ImportEntry = struct { name: []const u8, rel: []const u8 };

fn zigStringInner(arena: std.mem.Allocator, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| switch (c) {
        '"' => out.appendSlice(arena, "\\\"") catch @panic("oom"),
        '\\' => out.appendSlice(arena, "\\\\") catch @panic("oom"),
        '\n' => out.appendSlice(arena, "\\n") catch @panic("oom"),
        '\r' => out.appendSlice(arena, "\\r") catch @panic("oom"),
        '\t' => out.appendSlice(arena, "\\t") catch @panic("oom"),
        else => if (c < 0x20 or c == 0x7f) {
            out.print(arena, "\\x{x:0>2}", .{c}) catch @panic("oom");
        } else {
            out.append(arena, c) catch @panic("oom");
        },
    };
    return out.items;
}

fn importLess(_: void, a: ImportEntry, b: ImportEntry) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn ensureDirPath(io: std.Io, path: []const u8) !void {
    var cur: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, path, '/');
    const first = it.next() orelse return;
    if (first.len == 0) return;
    try cur.appendSlice(std.heap.page_allocator, first);
    while (it.next()) |seg| {
        try cur.append(std.heap.page_allocator, '/');
        try cur.appendSlice(std.heap.page_allocator, seg);
        std.Io.Dir.cwd().createDir(io, cur.items, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }
    std.heap.page_allocator.free(cur.items);
}

fn writeOut(arena: std.mem.Allocator, io: std.Io, out_dir: []const u8, rel_path: []const u8, data: []const u8) !void {
    const full = std.fmt.allocPrint(arena, "{s}/{s}", .{ out_dir, rel_path }) catch return error.OutOfMemory;
    if (std.mem.lastIndexOfScalar(u8, full, '/')) |slash| {
        const dir = full[0..slash];
        std.Io.Dir.cwd().createDir(io, out_dir, .default_dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        try ensureDirPath(io, dir);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full, .data = data });
}

fn emitNamespace(
    arena: std.mem.Allocator,
    io: std.Io,
    db: *lower.Db,
    nsi: *const lower.NsInfo,
    opts: Options,
    stats: *Stats,
) !void {
    var r = zigtype.Renderer.init(db, arena, nsi.full, nsi.apis_td orelse 0);
    var body: std.ArrayList(u8) = .empty;
    var used_names: std.StringHashMapUnmanaged(void) = .{};
    var type_names: std.StringHashMapUnmanaged(void) = .{};
    var skip_bits: std.StringHashMapUnmanaged(u8) = .{};
    var decl_names: std.ArrayList([]const u8) = .empty;
    for (nsi.decl_types.items) |td| try type_names.put(arena, db.short[td], {});

    // All names visible at namespace scope: generated parameter names must not shadow any of them.
    var avoid_names: std.StringHashMapUnmanaged(void) = .{};
    for (nsi.decl_types.items) |td| {
        try avoid_names.put(arena, db.short[td], {});
        try avoid_names.put(arena, overrides.typeRename(db.short[td]), {});
    }
    if (nsi.apis_td) |atd| {
        const api_ctx = db.ctxOf(.TypeDef, atd);
        const afr = db.fieldsOf(atd);
        var afi = afr.start;
        while (afi < afr.limit) : (afi += 1) {
            const af = db.rowAt(.Field, afi);
            if (!af.attributes.literal) continue;
            const anm = api_ctx.str(af.name);
            try avoid_names.put(arena, anm, {});
            try avoid_names.put(arena, try std.fmt.allocPrint(arena, "{s}_CONST", .{anm}), {});
        }
        const amr = db.methodsOf(atd);
        var ami = amr.start;
        while (ami < amr.limit) : (ami += 1) {
            try avoid_names.put(arena, api_ctx.str(db.rowAt(.MethodDef, ami).name), {});
        }
    }
    r.avoid = &avoid_names;

    // ---------------- constants ----------------
    if (nsi.apis_td) |apis_td| {
        r.cur_top = apis_td;
        const fr = db.fieldsOf(apis_td);
        var lines: std.ArrayList(ConstLine) = .empty;
        var fi = fr.start;
        while (fi < fr.limit) : (fi += 1) {
            const fctx = db.ctxOf(.Field, fi);
            const f = db.rowAt(.Field, fi);
            if (!f.attributes.literal) continue;
            const ft = sig.decodeField(arena, fctx, fctx.blob(f.signature)) catch {
                stats.warnings += 1;
                continue;
            };
            const raw_name = fctx.str(f.name);
            var override: ?[]const u8 = null;
            if (type_names.contains(raw_name)) {
                override = try std.fmt.allocPrint(arena, "{s}_CONST", .{raw_name});
                stats.collisions += 1;
                db.diag.print(arena, "collision: constant {s}::{s} renamed to {s}\n", .{ nsi.full, raw_name, override.? }) catch {};
            }
            if (renderConstantLine(&r, db, @intCast(fi), ft, override)) |line| {
                try lines.append(arena, line);
            }
        }
        std.mem.sort(ConstLine, lines.items, {}, constLess);
        if (lines.items.len > 0) {
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            ww(&body, arena, "// Section: Constants ({d})\n", .{lines.items.len});
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            var last_name: []const u8 = "";
            for (lines.items) |line| {
                if (used_names.contains(line.key) or std.mem.eql(u8, line.key, last_name)) {
                    stats.collisions += 1;
                    db.diag.print(arena, "collision: constant {s}::{s} (duplicate, skipped)\n", .{ nsi.full, line.key }) catch {};
                    continue;
                }
                try used_names.put(arena, line.key, {});
                try skip_bits.put(arena, line.key, 0);
                try decl_names.append(arena, line.key);
                last_name = line.key;
                try body.appendSlice(arena, line.code);
                stats.constants += 1;
            }
            try body.appendSlice(arena, "\n");
        }
    }

    // ---------------- types ----------------
    {
        r.cur_top = 0;
        const order: std.ArrayList([]const u8) = .empty;
        _ = order;
        var names: std.ArrayList([]const u8) = .empty;
        var groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
        for (nsi.decl_types.items) |td| {
            const nm = db.short[td];
            const gop = try groups.getOrPut(arena, nm);
            if (!gop.found_existing) {
                gop.value_ptr.* = .empty;
                try names.append(arena, nm);
            }
            try gop.value_ptr.append(arena, td);
        }
        if (names.items.len > 0) {
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            ww(&body, arena, "// Section: Types ({d})\n", .{names.items.len});
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            for (names.items) |nm| {
                const list = groups.get(nm).?.items;
                const zig_name = naming.ident(arena, overrides.typeRename(nm));
                if (used_names.contains(nm)) {
                    stats.collisions += 1;
                    db.diag.print(arena, "collision: type {s}::{s}\n", .{ nsi.full, nm }) catch {};
                }
                try used_names.put(arena, nm, {});
                try skip_bits.put(arena, overrides.typeRename(nm), 0);
                try decl_names.append(arena, overrides.typeRename(nm));
                r.cur_top = db.top[list[0]];
                if (list.len == 1 and db.arch[list[0]] == lower.ARCH_ALL) {
                    emitTypeBody(&r, db, list[0], "pub const ", zig_name, "", &body, stats);
                } else {
                    stats.arch_variants += 1;
                    for (list) |td| {
                        const vname = try std.fmt.allocPrint(arena, "{s}__{s}", .{ zig_name, archSuffix(arena, db.arch[td]) });
                        emitTypeBody(&r, db, td, "const ", vname, "", &body, stats);
                    }
                    ww(&body, arena, "pub const {s} = switch (builtin.target.cpu.arch) {{\n", .{zig_name});
                    var arch_covered: u8 = 0;
                    for (list) |td| {
                        const bits = db.arch[td];
                        const vname = try std.fmt.allocPrint(arena, "{s}__{s}", .{ zig_name, archSuffix(arena, bits) });
                        if (bits & lower.ARCH_X86 != 0 and (arch_covered & lower.ARCH_X86 == 0)) {
                            ww(&body, arena, "    .x86 => {s},\n", .{vname});
                            arch_covered |= lower.ARCH_X86;
                        }
                        if (bits & lower.ARCH_X64 != 0 and (arch_covered & lower.ARCH_X64 == 0)) {
                            ww(&body, arena, "    .x86_64 => {s},\n", .{vname});
                            arch_covered |= lower.ARCH_X64;
                        }
                        if (bits & lower.ARCH_ARM64 != 0 and (arch_covered & lower.ARCH_ARM64 == 0)) {
                            ww(&body, arena, "    .aarch64 => {s},\n", .{vname});
                            arch_covered |= lower.ARCH_ARM64;
                        }
                    }
                    ww(&body, arena, "    else => @compileError(\"{s} is not supported on this architecture\"),\n}};\n", .{nm});
                    try skip_bits.put(arena, overrides.typeRename(nm), lower.ARCH_ALL & ~arch_covered);
                }
            }
            try body.appendSlice(arena, "\n");
        }
    }

    // ---------------- functions ----------------
    if (nsi.apis_td) |apis_td| {
        r.cur_top = apis_td;
        const mr = db.methodsOf(apis_td);
        var fnbuf: std.ArrayList(u8) = .empty;
        var fn_count: u32 = 0;
        var groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
        var order: std.ArrayList([]const u8) = .empty;
        var mi = mr.start;
        while (mi < mr.limit) : (mi += 1) {
            const m = db.rowAt(.MethodDef, mi);
            if (!m.attributes.pinvoke_impl) continue;
            const nm = db.ctxOf(.MethodDef, mi).str(m.name);
            const gop = try groups.getOrPut(arena, nm);
            if (!gop.found_existing) {
                gop.value_ptr.* = .empty;
                try order.append(arena, nm);
            }
            try gop.value_ptr.append(arena, @intCast(mi));
        }
        for (order.items) |raw_name| {
            const list = groups.get(raw_name).?.items;
            if (used_names.contains(raw_name)) {
                stats.collisions += 1;
                db.diag.print(arena, "collision: function {s}::{s} (arch masks:", .{ nsi.full, raw_name }) catch {};
                for (list) |mmi| db.diag.print(arena, " {d}", .{db.archOfMethod(mmi)}) catch {};
                db.diag.print(arena, ")\n", .{}) catch {};
            }
            try used_names.put(arena, raw_name, {});
            try skip_bits.put(arena, raw_name, 0);
            try decl_names.append(arena, raw_name);
            const first_mask = db.archOfMethod(list[0]);
            if (list.len == 1 and first_mask == lower.ARCH_ALL) {
                const before = stats.functions;
                emitFunction(&r, db, list[0], &fnbuf, stats, raw_name, "pub ");
                if (stats.functions > before) fn_count += 1;
                continue;
            }
            // Several rows share a name: architecture variants (or real overloads).
            var nmask: usize = 0;
            var masks: [16]u8 = undefined;
            for (list) |mmi| {
                const am = db.archOfMethod(mmi);
                var seen = false;
                for (masks[0..nmask]) |em| {
                    if (em == am) {
                        seen = true;
                        break;
                    }
                }
                if (!seen and nmask < masks.len) {
                    masks[nmask] = am;
                    nmask += 1;
                }
            }
            var vlist: []const u32 = list;
            if (nmask <= 1) {
                if (list.len > 1) {
                    stats.warnings += 1;
                    db.diag.print(arena, "warning: {d} overloads of {s}::{s} with the same architecture; keeping first\n", .{ list.len, nsi.full, raw_name }) catch {};
                }
                if (first_mask == lower.ARCH_ALL) {
                    const before = stats.functions;
                    emitFunction(&r, db, list[0], &fnbuf, stats, raw_name, "pub ");
                    if (stats.functions > before) fn_count += 1;
                    continue;
                }
                vlist = list[0..1];
            }
            for (vlist) |mmi| {
                const vname = try std.fmt.allocPrint(arena, "{s}__{s}", .{ raw_name, archSuffix(arena, db.archOfMethod(mmi)) });
                const before = stats.functions;
                emitFunction(&r, db, mmi, &fnbuf, stats, vname, "");
                if (stats.functions > before) fn_count += 1;
            }
            ww(&fnbuf, arena, "pub const {s} = switch (builtin.target.cpu.arch) {{\n", .{naming.ident(arena, raw_name)});
            var covered: u8 = 0;
            for (vlist) |mmi| {
                const bits = db.archOfMethod(mmi);
                const vname = try std.fmt.allocPrint(arena, "{s}__{s}", .{ raw_name, archSuffix(arena, bits) });
                const vi = naming.ident(arena, vname);
                if (bits & lower.ARCH_X86 != 0 and (covered & lower.ARCH_X86 == 0)) {
                    ww(&fnbuf, arena, "    .x86 => {s},\n", .{vi});
                    covered |= lower.ARCH_X86;
                }
                if (bits & lower.ARCH_X64 != 0 and (covered & lower.ARCH_X64 == 0)) {
                    ww(&fnbuf, arena, "    .x86_64 => {s},\n", .{vi});
                    covered |= lower.ARCH_X64;
                }
                if (bits & lower.ARCH_ARM64 != 0 and (covered & lower.ARCH_ARM64 == 0)) {
                    ww(&fnbuf, arena, "    .aarch64 => {s},\n", .{vi});
                    covered |= lower.ARCH_ARM64;
                }
            }
            ww(&fnbuf, arena, "    else => @compileError(\"{s} is not supported on this architecture\"),\n}};\n", .{raw_name});
            try skip_bits.put(arena, raw_name, lower.ARCH_ALL & ~covered);
            fn_count += 1;
        }
        if (fn_count > 0) {
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            ww(&body, arena, "// Section: Functions ({d})\n", .{fn_count});
            ww(&body, arena, "//--------------------------------------------------------------------------------\n", .{});
            try body.appendSlice(arena, fnbuf.items);
            try body.appendSlice(arena, "\n");
        }
    }

    // ---------------- assemble ----------------
    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, spdx_header);
    ww(&file, arena, "//! NOTE: this file is autogenerated by win32zig from Win32 metadata {s}, DO NOT MODIFY\n", .{opts.metadata_version});
    ww(&file, arena, "const std = @import(\"std\");\n", .{});
    ww(&file, arena, "const builtin = @import(\"builtin\");\n", .{});

    if (r.uses_runtime or r.imports.count() > 0 or nsi.children.items.len > 0) {
        var entries: std.ArrayList(ImportEntry) = .empty;
        var it = r.imports.keyIterator();
        while (it.next()) |k| {
            const p = naming.namespacePath(arena, k.*);
            const rel = naming.relativeImport(arena, nsi.path.file_path, p.file_path);
            try entries.append(arena, .{ .name = p.alias, .rel = rel });
        }
        std.mem.sort(ImportEntry, entries.items, {}, importLess);
        for (entries.items) |e| {
            ww(&file, arena, "const {s} = @import(\"{s}\");\n", .{ e.name, e.rel });
        }
        if (r.uses_runtime) {
            const rel = naming.relativeImport(arena, nsi.path.file_path, "win32/zig.zig");
            ww(&file, arena, "const zig = @import(\"{s}\");\n", .{rel});
        }
        var children: std.ArrayList(ImportEntry) = .empty;
        for (nsi.children.items) |cidx| {
            const c = db.namespaces[cidx];
            const rel = naming.relativeImport(arena, nsi.path.file_path, c.path.file_path);
            const last = c.path.segs[c.path.segs.len - 1];
            try children.append(arena, .{ .name = last, .rel = rel });
        }
        std.mem.sort(ImportEntry, children.items, {}, importLess);
        for (children.items) |e| {
            ww(&file, arena, "pub const {s} = @import(\"{s}\");\n", .{ e.name, e.rel });
        }
        if (entries.items.len > 0 or r.uses_runtime or r.imports.count() > 0) try file.appendSlice(arena, "\n");
    }
    try file.appendSlice(arena, body.items);
    var has_skips = false;
    {
        var sit = skip_bits.valueIterator();
        while (sit.next()) |v| {
            if (v.* != 0) {
                has_skips = true;
                break;
            }
        }
    }
    if (!has_skips) {
        // Compact self-test when every declaration is available on all targets.
        ww(&file, arena, "\ntest {{\n    @setEvalBranchQuota(comptime @import(\"std\").meta.declarations(@This()).len * 4 + 20000);\n    if (!builtin.is_test) return;\n    inline for (comptime @import(\"std\").meta.declarations(@This())) |decl| {{\n        const name = if (@TypeOf(decl) == [:0]const u8) decl else decl.name;\n        _ = @field(@This(), name);\n    }}\n}}\n", .{});
    } else {
        ww(&file, arena, "\ntest {{\n    @setEvalBranchQuota(comptime @import(\"std\").meta.declarations(@This()).len * 4 + 20000);\n    if (!builtin.is_test) return;\n    switch (builtin.target.cpu.arch) {{\n", .{});
        const arch_targets = [_]struct { bits: u8, tag: []const u8 }{
            .{ .bits = lower.ARCH_X86, .tag = ".x86" },
            .{ .bits = lower.ARCH_X64, .tag = ".x86_64" },
            .{ .bits = lower.ARCH_ARM64, .tag = ".aarch64" },
        };
        for (arch_targets) |at| {
            ww(&file, arena, "        {s} => {{\n", .{at.tag});
            for (decl_names.items) |nm| {
                const sk = skip_bits.get(nm) orelse 0;
                if ((sk & at.bits) != 0) continue;
                ww(&file, arena, "            _ = @field(@This(), \"{s}\");\n", .{zigStringInner(arena, nm)});
            }
            ww(&file, arena, "        }},\n", .{});
        }
        ww(&file, arena, "        else => {{}},\n    }}\n}}\n", .{});
    }

    try writeOut(arena, io, opts.out_dir, nsi.path.file_path, file.items);
}

fn emitRoot(arena: std.mem.Allocator, io: std.Io, db: *lower.Db, opts: Options) !void {
    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, spdx_header);
    ww(&file, arena, "//! NOTE: this file is autogenerated by win32zig from Win32 metadata {s}, DO NOT MODIFY\n", .{opts.metadata_version});
    ww(&file, arena, "//! Import `win32` and reach every namespace through the tree, e.g. `win32.ui.windows_and_messaging`.\n", .{});
    for (db.namespaces, 0..) |nsi, idx| {
        _ = idx;
        if (nsi.path.segs.len != 1) continue;
        const nm = nsi.path.segs[0];
        const rel = naming.relativeImport(arena, "win32.zig", nsi.path.file_path);
        ww(&file, arena, "pub const {s} = @import(\"{s}\");\n", .{ nm, rel });
    }
    ww(&file, arena, "pub const zig = @import(\"win32/zig.zig\");\n", .{});
    try writeOut(arena, io, opts.out_dir, "win32.zig", file.items);
}

fn replaceAll(arena: std.mem.Allocator, input: []const u8, needle: []const u8, replacement: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = input;
    while (std.mem.indexOf(u8, rest, needle)) |i| {
        out.appendSlice(arena, rest[0..i]) catch @panic("oom");
        out.appendSlice(arena, replacement) catch @panic("oom");
        rest = rest[i + needle.len ..];
    }
    out.appendSlice(arena, rest) catch @panic("oom");
    return out.items;
}

pub const EmitResult = struct {
    stats: Stats,
};

pub fn generate(arena: std.mem.Allocator, io: std.Io, db: *lower.Db, opts: Options) !Stats {
    var stats: Stats = .{};
    // clean output win32 dir
    const win32_dir = try std.fmt.allocPrint(arena, "{s}/win32", .{opts.out_dir});
    std.Io.Dir.cwd().deleteTree(io, win32_dir) catch {};
    // count skipped typedefs
    for (0..db.bundle.count(.TypeDef)) |i| {
        if (db.parent[i] == null and db.kind[i] == .skip) stats.skipped_types += 1;
    }
    for (db.namespaces) |*nsi| {
        try emitNamespace(arena, io, db, nsi, opts, &stats);
    }
    try emitRoot(arena, io, db, opts);

    // copy runtime helpers
    try writeOut(arena, io, opts.out_dir, "win32/zig.zig",
        try std.Io.Dir.cwd().readFileAlloc(io, opts.runtime_file, arena, .unlimited));

    // copy templates with version substitution
    const files: []const []const u8 = &.{
        "build.zig",
        "build.zig.zon",
        "README.md",
        "README_zh.md",
        "LICENSE",
        ".gitignore",
        ".gitattributes",
    };
    for (files) |f| {
        const content = try std.Io.Dir.cwd().readFileAlloc(io, std.fmt.allocPrint(arena, "{s}/{s}", .{ opts.template_dir, f }) catch @panic("oom"), arena, .unlimited);
        var replaced: []const u8 = replaceAll(arena, content, "__VERSION__", opts.metadata_version);
        replaced = replaceAll(arena, replaced, "__ZIG_VERSION__", opts.zig_version);
        try writeOut(arena, io, opts.out_dir, f, replaced);
    }

    // generation report
    var report: std.ArrayList(u8) = .empty;
    ww(&report, arena, "# win32zig generation report\n# metadata version: {s}\n# winmd assemblies:", .{opts.metadata_version});
    for (opts.inputs) |inp| ww(&report, arena, " {s}", .{inp});
    ww(&report, arena, "\n# zig: {s}\n\n", .{opts.zig_version});
    ww(&report, arena, "namespaces = {d}\n", .{db.namespaces.len});
    ww(&report, arena, "enums = {d}\n", .{stats.enums});
    ww(&report, arena, "records = {d}\n", .{stats.records});
    ww(&report, arena, "coms = {d}\n", .{stats.coms});
    ww(&report, arena, "delegates = {d}\n", .{stats.delegates});
    ww(&report, arena, "handles = {d}\n", .{stats.handles});
    ww(&report, arena, "aliases = {d}\n", .{stats.aliases});
    ww(&report, arena, "functions = {d}\n", .{stats.functions});
    ww(&report, arena, "constants = {d}\n", .{stats.constants});
    ww(&report, arena, "arch_variant_types = {d}\n", .{stats.arch_variants});
    ww(&report, arena, "skipped_top_level_types = {d}\n", .{stats.skipped_types});
    ww(&report, arena, "collisions = {d}\n", .{stats.collisions});
    ww(&report, arena, "warnings = {d}\n", .{stats.warnings});
    ww(&report, arena, "attr_decode_failures = {d}\n\n", .{db.attrs.failed});
    try report.appendSlice(arena, db.diag.items);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = (std.fmt.allocPrint(arena, "{s}/GENERATION_REPORT.txt", .{opts.out_dir}) catch @panic("oom")), .data = report.items });
    return stats;
}
