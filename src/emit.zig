// SPDX-License-Identifier: ISC
const std = @import("std");
const md = @import("md.zig");
const ir = @import("ir.zig");
const layout = @import("layout.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");
const lower = @import("lower.zig");
const zigtype = @import("zigtype.zig");

const spdx_header = "// SPDX-License-Identifier: ISC\n";
const FIELD_ATTRIBUTE_LITERAL: u32 = 0x00000040;
const FIELD_ATTRIBUTE_STATIC: u32 = 0x00000010;
const TYPE_ATTRIBUTE_EXPLICIT_LAYOUT: u32 = 0x00000010;
const METHOD_ATTRIBUTE_PINVOKE_IMPL: u32 = 0x00002000;

pub const Options = struct {
    out_dir: []const u8,
    metadata_version: []const u8 = "unknown",
    api_report: ?[]const u8 = null,
    generation_report: ?[]const u8 = null,
    runtime_file: []const u8 = "runtime/zig.zig",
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

const EnumMember = layout.EnumMember;
fn ww(buf: *std.ArrayList(u8), arena: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    buf.print(arena, fmt, args) catch @panic("oom");
}

/// One predicted layout fact, rendered as a comptime assertion.
const LayoutAssert = struct {
    /// Zig path of the record type, relative to the namespace file.
    type_path: []const u8,
    /// Zig identifier of the record type.
    type_name: []const u8,
    /// Architectures this prediction applies to.
    arch: u8,
    /// Predicted size in bytes.
    size: u32,
    /// Predicted alignment in bytes.
    alignment: u32,
    /// Predicted field offsets, in declaration order.
    fields: []const layout.FieldFact,
    /// True when the record is emitted as a union. Zig has no `@offsetOf` for
    /// unions, so only the extent of a union is asserted.
    is_union: bool,
};

const primIntInfo = layout.primIntInfo;
const signExtend = layout.signExtend;

fn unwrapCmod(t: *const ir.Type) *const ir.Type {
    return ir.unwrapModified(t);
}

const naturalAlign = layout.naturalAlign;
const recordAlign = layout.recordAlign;

fn recordAbiFailure(db: *lower.Db, kind: []const u8, name: []const u8, reason: []const u8) void {
    db.failures += 1;
    db.diag.print(db.arena, "error: unsupported {s} ABI for {s}: {s}\n", .{ kind, name, reason }) catch {};
}

fn recordEnumFailure(db: *lower.Db, td: u32, err: anyerror) void {
    db.failures += 1;
    db.diag.print(db.arena, "error: invalid enum {s}::{s}: {s}; refusing silent u32 fallback\n", .{ db.ns[td], db.full[td], @errorName(err) }) catch {};
}

fn comCallconv(db: *lower.Db, td: u32, method: []const u8, sig: *const ir.MethodSig) []const u8 {
    const name = sig.calling_convention_name;
    const supported = std.mem.eql(u8, name, "ThisCall") or std.mem.eql(u8, name, "StdCall") or
        std.mem.eql(u8, name, "Winapi") or std.mem.eql(u8, name, "Cdecl") or std.mem.eql(u8, name, "C") or
        std.mem.eql(u8, name, "FastCall") or std.mem.eql(u8, name, "Default") or std.mem.eql(u8, name, "Unmanaged");
    if (!supported) recordAbiFailure(db, "COM method", std.fmt.allocPrint(db.arena, "{s}.{s}", .{ db.full[td], method }) catch @panic("oom"), name);
    return overrides.callconvFromMethodSig(sig);
}

const typedefUnderlying = layout.typedefUnderlying;
const enumInfoFor = layout.enumInfoFor;
const StructEnumInfo = layout.EnumInfo;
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

fn emitEnum(db: *lower.Db, td: u32, prefix: []const u8, name: []const u8, indent: []const u8, buf: *std.ArrayList(u8), stats: *Stats) void {
    const arena = db.arena;
    const info = enumInfoFor(db, td) catch |err| {
        recordEnumFailure(db, td, err);
        return;
    };
    stats.enums += 1;
    if (info.members.len == 0) {
        // Zig rejects an enum without members. The metadata declares such a
        // type with an underlying integer but no literal values, so it is
        // projected as that integer type instead of an unusable enum.
        ww(buf, arena, "{s}{s}{s} = {s};\n", .{ indent, prefix, name, enumTag(arena, info.bits, info.signed) });
        stats.warnings += 1;
        return;
    }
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
    stats.records += 1;
    const row = db.rowAt(.TypeDef, td);
    var is_union = (row.uint("attributes") & TYPE_ATTRIBUTE_EXPLICIT_LAYOUT) != 0;
    const fr = db.fieldsOf(td);
    var field_count: u32 = 0;
    {
        var fi0 = fr.start;
        while (fi0 < fr.limit) : (fi0 += 1) {
            if (db.field_offsets.contains(fi0)) {
                is_union = true;
            }
            const f0 = db.rowAt(.Field, fi0);
            if ((f0.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) == 0) field_count += 1;
        }
    }
    const kids = db.children[td];
    const record_align = recordAlign(db, td, 0);
    ww(buf, arena, "{s}{s}{s} = extern {s} {{\n", .{ indent, prefix, name, if (is_union) "union" else "struct" });

    const deep = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch @panic("oom");
    for (kids) |kid| {
        const kname = naming.ident(arena, overrides.typeRename(db.emit_name[kid]));
        emitTypeBody(r, db, kid, "pub const ", kname, deep, buf, stats);
    }

    const pack: u32 = db.pack_map.get(td) orelse 0;
    // Zig 0.17 has no `extern struct align(N)`. When a record needs more
    // alignment than its fields provide — an audited SIMD override, for
    // example — the first instance field carries it. A trailing field would
    // instead enlarge the record, which changes its ABI.
    var max_field_align: u32 = 1;
    {
        var fi0 = fr.start;
        while (fi0 < fr.limit) : (fi0 += 1) {
            const f0 = db.rowAt(.Field, fi0);
            if ((f0.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
            const a = layout.effectiveFieldAlign(db, td, f0.typeNode("signature"), 0);
            if (a > max_field_align) max_field_align = a;
        }
    }
    const needs_forced_alignment = record_align > max_field_align;
    var forced_alignment = false;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        const fname = naming.ident(arena, f.str("name"));
        const t = f.typeNode("signature");
        const fconst = db.attrs.has(@backingInt(ir.Table.Field), fi, "Const");
        const text = r.render(t, fconst, false);
        if (pack == 1 or pack == 2 or pack == 4) {
            // The packing size caps a field's alignment on every platform, so
            // the decision is made for the widest pointer width the binding
            // can be compiled for: a pointer-sized field is capped on a 64-bit
            // target as well.
            const widest = layout.naturalAlignAt(db, t, layout.widest_pointer_bytes, 0);
            if (pack < widest) {
                ww(buf, arena, "{s}    {s}: {s} align({d}),\n", .{ indent, fname, text, pack });
                continue;
            }
        }
        if (needs_forced_alignment and !forced_alignment) {
            ww(buf, arena, "{s}    {s}: {s} align({d}),\n", .{ indent, fname, text, record_align });
            forced_alignment = true;
            continue;
        }
        ww(buf, arena, "{s}    {s}: {s},\n", .{ indent, fname, text });
    }
    if (field_count == 0 and kids.len == 0) {
        ww(buf, arena, "{s}    _placeholder: u8,\n", .{indent});
    }
    ww(buf, arena, "{s}}};\n", .{indent});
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
    stats.delegates += 1;
    var cc: []const u8 = ".winapi";
    if (db.attrs.find(@backingInt(ir.Table.TypeDef), td, "UnmanagedFunctionPointer")) |a| {
        if (a.fixed.len > 0) {
            cc = overrides.callconvFromUnmanagedAttr(a.fixed[0].asUint());
            if (!overrides.isSupportedUnmanagedCallconv(a.fixed[0].asUint())) {
                recordAbiFailure(db, "delegate", db.full[td], "unsupported UnmanagedFunctionPointer convention");
                return;
            }
        } else {
            recordAbiFailure(db, "delegate", db.full[td], "missing UnmanagedFunctionPointer convention");
            return;
        }
    }
    const mr = db.methodsOf(td);
    var invoke_idx: ?u32 = null;
    var mi = mr.start;
    while (mi < mr.limit) : (mi += 1) {
        const m = db.rowAt(.MethodDef, mi);
        if (std.mem.eql(u8, m.str("name"), "Invoke")) {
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
    const ms = m.methodSig("signature");
    // The attribute is authoritative for a delegate. Its Invoke MethodSig
    // describes the managed invocation shape, not an independent ABI choice.
    // param rows by sequence
    const pr = db.paramsOf(idx);
    var out: std.ArrayList(u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .{};
    for (ms.parameter_types, 0..) |pt, i| {
        if (i > 0) out.appendSlice(arena, ", ") catch @panic("oom");
        const seq: u32 = @intCast(i + 1);
        var pname: []const u8 = "";
        var is_const = false;
        var pi = pr.start;
        while (pi < pr.limit) : (pi += 1) {
            const prow = db.rowAt(.Param, pi);
            if (prow.uint("sequence") == seq) {
                pname = prow.str("name");
                is_const = db.attrs.has(@backingInt(ir.Table.Param), pi, "Const");
                break;
            }
        }
        const fixed_name = uniqueParamName(arena, pname, seq, &used, null, r.avoid);
        const text = r.render(pt, is_const, false);
        out.print(arena, "{s}: {s}", .{ fixed_name, text }) catch @panic("oom");
    }
    const ret = r.render(ms.return_type, false, false);
    if (ms.vararg()) {
        if (ms.parameter_types.len > 0) out.appendSlice(arena, ", ...") catch @panic("oom") else out.appendSlice(arena, "...") catch @panic("oom");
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

fn guidString(arena: std.mem.Allocator, fixed: []const ir.AttrValue) ?[]const u8 {
    if (fixed.len == 1) {
        if (fixed[0] == .string) {
            if (fixed[0].string) |s| return s;
        }
    }
    if (fixed.len < 11) return null;
    const d1: u32 = @truncate(fixed[0].asUint());
    const d2: u16 = @truncate(fixed[1].asUint());
    const d3: u16 = @truncate(fixed[2].asUint());
    var b: [8]u8 = undefined;
    for (0..8) |i| b[i] = @truncate(fixed[3 + i].asUint());
    return std.fmt.allocPrint(arena, "{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ d1, d2, d3, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7] }) catch @panic("oom");
}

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
    stats.coms += 1;
    const inner = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch @panic("oom");

    // IID
    if (db.attrs.find(@backingInt(ir.Table.TypeDef), td, "Guid")) |ga| {
        if (guidString(arena, ga.fixed)) |g| {
            r.uses_runtime = true;
            const base_name = if (std.mem.startsWith(u8, name, "@\"")) name[2 .. name.len - 1] else name;
            ww(buf, arena, "{s}const IID_{s}_Value = zig.Guid.initString(\"{s}\");\n", .{ indent, base_name, g });
            ww(buf, arena, "{s}pub const IID_{s} = &IID_{s}_Value;\n", .{ indent, base_name, base_name });
        } else {
            recordAbiFailure(db, "GUID", db.full[td], "expected one string or 11 integer attribute arguments");
        }
    }

    var zig_method_names: std.AutoHashMapUnmanaged(u32, []const u8) = .{};
    {
        var used_m: std.StringHashMapUnmanaged(void) = .{};
        const mr0 = db.methodsOf(td);
        var mi0 = mr0.start;
        while (mi0 < mr0.limit) : (mi0 += 1) {
            const m0 = db.rowAt(.MethodDef, mi0);
            const raw0 = m0.str("name");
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
        const mname_raw = m.str("name");
        if (mname_raw.len == 0 or mname_raw[0] == '.') continue;
        const ms = m.methodSig("signature");
        const mname = zig_method_names.get(@intCast(mi)) orelse continue;
        const cc = comCallconv(db, td, mname_raw, &ms);
        ww(buf, arena, "{s}    {s}: *const fn(*const {s}", .{ inner, mname, name });
        const pr = db.paramsOf(@intCast(mi));
        var i: usize = 0;
        while (i < ms.parameter_types.len) : (i += 1) {
            const seq: u32 = @intCast(i + 1);
            var is_const = false;
            var pi = pr.start;
            while (pi < pr.limit) : (pi += 1) {
                const prow = db.rowAt(.Param, pi);
                if (prow.uint("sequence") == seq) {
                    is_const = db.attrs.has(@backingInt(ir.Table.Param), pi, "Const");
                    break;
                }
            }
            ww(buf, arena, ", {s}", .{r.render(ms.parameter_types[i], is_const, false)});
        }
        const ret = r.render(ms.return_type, false, false);
        ww(buf, arena, ") callconv({s}) {s},\n", .{ cc, ret });
    }
    if (base_decl == null and mr.limit == mr.start) {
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
            const raw2 = db.rowAt(.MethodDef, mi2).str("name");
            if (raw2.len > 0) com_avoid.put(arena, raw2, {}) catch @panic("oom");
        }
    }
    mi = mr.start;
    while (mi < mr.limit) : (mi += 1) {
        const m = db.rowAt(.MethodDef, mi);
        const mname_raw = m.str("name");
        if (mname_raw.len == 0 or mname_raw[0] == '.') continue;
        const ms = m.methodSig("signature");
        const mname = zig_method_names.get(@intCast(mi)) orelse continue;
        const pr = db.paramsOf(@intCast(mi));
        var params: std.ArrayList(u8) = .empty;
        var args: std.ArrayList(u8) = .empty;
        var used: std.StringHashMapUnmanaged(void) = .{};
        var i: usize = 0;
        while (i < ms.parameter_types.len) : (i += 1) {
            const seq: u32 = @intCast(i + 1);
            var pname: []const u8 = "";
            var is_const = false;
            var pi = pr.start;
            while (pi < pr.limit) : (pi += 1) {
                const prow = db.rowAt(.Param, pi);
                if (prow.uint("sequence") == seq) {
                    pname = prow.str("name");
                    is_const = db.attrs.has(@backingInt(ir.Table.Param), pi, "Const");
                    break;
                }
            }
            const fixed_name = uniqueParamName(arena, pname, seq, &used, mname_raw, &com_avoid);
            const text = r.render(ms.parameter_types[i], is_const, false);
            params.print(arena, ", {s}: {s}", .{ fixed_name, text }) catch @panic("oom");
            args.print(arena, ", {s}", .{fixed_name}) catch @panic("oom");
        }
        const ret = r.render(ms.return_type, false, false);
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
    const m = db.rowAt(.MethodDef, mi);
    const mname_raw = m.str("name");
    const im_idx = db.impl_map.get(mi) orelse return;
    const im = db.rowAt(.ImplMap, im_idx);
    const ms = m.methodSig("signature");
    const module_name = if (db.bundle.globalHandle(im.handle("importScope"))) |sid| db.bundle.row(.ModuleRef, sid).str("name") else "";
    const lib = libName(arena, module_name);
    const entry = im.str("importName");
    const cc_raw: u3 = @intCast(im.uint("attributes") & 7);
    var cc = overrides.callconvFromImplMap(cc_raw);
    if (!overrides.isSupportedImplMapCallconv(cc_raw)) {
        recordAbiFailure(db, "function", decl_name, "unsupported ImplMap calling convention");
        return;
    }
    // x86 stdcall cannot carry a variable argument list. `.c` maps to cdecl on
    // x86 and to the native ABI on x86_64/aarch64, so it is correct everywhere.
    if (ms.vararg()) cc = ".c";
    const mname = naming.ident(arena, decl_name);

    const pr = db.paramsOf(mi);
    var params: std.ArrayList(u8) = .empty;
    var types_only: std.ArrayList(u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .{};
    var i: usize = 0;
    while (i < ms.parameter_types.len) : (i += 1) {
        const seq: u32 = @intCast(i + 1);
        var pname: []const u8 = "";
        var is_const = false;
        var pi = pr.start;
        while (pi < pr.limit) : (pi += 1) {
            const prow = db.rowAt(.Param, pi);
            if (prow.uint("sequence") == seq) {
                pname = prow.str("name");
                is_const = db.attrs.has(@backingInt(ir.Table.Param), pi, "Const");
                break;
            }
        }
        const text = r.render(ms.parameter_types[i], is_const, false);
        if (i > 0) {
            types_only.appendSlice(arena, ", ") catch @panic("oom");
        }
        types_only.appendSlice(arena, text) catch @panic("oom");
        const fixed_name = uniqueParamName(arena, pname, seq, &used, mname_raw, r.avoid);
        params.print(arena, "{s}: {s}", .{ fixed_name, text }) catch @panic("oom");
        if (i + 1 < ms.parameter_types.len) params.appendSlice(arena, ", ") catch @panic("oom");
    }
    if (ms.vararg()) {
        if (ms.parameter_types.len > 0) {
            params.appendSlice(arena, ", ...") catch @panic("oom");
            types_only.appendSlice(arena, ", ...") catch @panic("oom");
        } else {
            params.appendSlice(arena, "...") catch @panic("oom");
        }
    }
    const ret = r.render(ms.return_type, false, false);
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

fn constWidthBits(v: *const ir.ValueNode, fallback: u32) u32 {
    return switch (v.tag) {
        .int => v.int.width,
        .float => v.float.width,
        else => fallback,
    };
}

fn constSigned(v: *const ir.ValueNode, default: bool) bool {
    return switch (v.tag) {
        .int => v.int.signed,
        .enum_ => if (v.enum_) |e| constSigned(e.value, default) else default,
        .boxed => if (v.boxed_value) |inner| constSigned(inner, default) else default,
        else => default,
    };
}

fn stringLiteral(arena: std.mem.Allocator, s: []const u8) []const u8 {
    return std.fmt.allocPrint(arena, "\"{s}\"", .{zigStringInner(arena, s)}) catch @panic("oom");
}

fn renderConstantLine(r: *zigtype.Renderer, db: *lower.Db, fi: u32, field_type: *const ir.Type, name_override: ?[]const u8) ?ConstLine {
    const arena = db.arena;
    const f = db.rowAt(.Field, fi);
    const raw_name = f.str("name");
    if (raw_name.len == 0) return null;
    const cidx = db.const_map.get(md.parentKey(@backingInt(ir.Table.Field), fi)) orelse return null;
    const c = db.rowAt(.Constant, cidx);
    const value = c.valueNode("value");
    const key = name_override orelse raw_name;
    const name = naming.ident(arena, key);
    const t = unwrapCmod(field_type);
    const raw = md.constUnsigned(value);
    const bits = constWidthBits(value, 32);

    switch (t.*) {
        .typedef, .typeref, .typespec => {
            const n = db.bundle.nameOfType(t);
            if (overrides.redirect(n.ns, n.name)) |reg| {
                if (std.mem.eql(u8, reg.text, "zig.Guid")) {
                    r.uses_runtime = true;
                    const gs = if (value.tag == .string or value.tag == .value) value.string else null;
                    if (gs == null) return null;
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.Guid.initString({s});\n", .{ name, stringLiteral(arena, gs.?) }) catch @panic("oom") };
                }
                if (reg.kind != .native) {
                    r.uses_runtime = true;
                    const ty: []const u8 = if (reg.kind == .string_u8) "[*:0]align(1) const u8" else "[*:0]align(1) const u16";
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ty }) catch @panic("oom") };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ty, sv }) catch @panic("oom") };
                }
                if (std.mem.startsWith(u8, reg.text, "zig.")) r.uses_runtime = true;
                if (reg.optional) {
                    r.uses_runtime = true;
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, reg.text }) catch @panic("oom") };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, reg.text, sv }) catch @panic("oom") };
                }
                const signed = std.mem.eql(u8, reg.text, "i32") or std.mem.eql(u8, reg.text, "i16") or std.mem.eql(u8, reg.text, "isize") or std.mem.eql(u8, reg.text, "zig.HRESULT") or constSigned(value, false);
                const lit: i128 = if (signed) @as(i128, signExtend(raw, @intCast(@max(bits, 1)))) else @as(i128, raw);
                if (std.mem.eql(u8, reg.text, "std.os.windows.NTSTATUS")) {
                    const raw_u32: u32 = @truncate(raw);
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, reg.text, raw_u32 }) catch @panic("oom") };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, reg.text, lit }) catch @panic("oom") };
            }
            const cands = db.lookup(n.ns, n.name);
            for (cands) |td| {
                if (db.kind[td] != .enum_) continue;
                const info = enumInfoFor(db, td) catch |err| {
                    recordEnumFailure(db, td, err);
                    continue;
                };
                const val: i128 = if (info.signed) @as(i128, signExtend(raw, @intCast(@max(bits, 1)))) else @as(i128, raw);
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
                if (member_name) |mn| {
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = {s}.{s};\n", .{ name, eq, naming.ident(arena, mn) }) catch @panic("oom") };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, eq, val }) catch @panic("oom") };
            }
            if (cands.len > 0) {
                const td = cands[0];
                if (db.kind[td] == .handle) {
                    r.uses_runtime = true;
                    const ht = r.namedRef(n.ns, n.name);
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ht }) catch @panic("oom") };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ht, sv }) catch @panic("oom") };
                }
                if (db.kind[td] == .typedef_alias) {
                    if (typedefUnderlying(db, td)) |u| {
                        const uu = unwrapCmod(u);
                        if (uu.* == .primitive) {
                            if (primIntInfo(uu.primitive.code)) |ii| {
                                const lit: i128 = if (ii.signed) signExtend(raw, @intCast(@max(bits, 1))) else raw;
                                const tt = r.namedRef(n.ns, n.name);
                                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch @panic("oom") };
                            }
                        }
                        // Explicitly projected typedef aliases (HTREEITEM and
                        // similar NativeTypedefs) use typedConst so pointer-sized
                        // or opaque-backed values keep their declared type.
                        const tt = r.namedRef(n.ns, n.name);
                        r.uses_runtime = true;
                        const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                        if (raw == 0 and std.mem.startsWith(u8, tt, "?")) {
                            return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, tt[1..] }) catch @panic("oom") };
                        }
                        return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, tt, sv }) catch @panic("oom") };
                    }
                }
            }
            statsConstWarn(db, raw_name, n.name);
            return null;
        },
        .primitive => {
            const code = t.primitive.code;
            if (primIntInfo(code)) |ii| {
                const lit: i128 = if (ii.signed) @as(i128, signExtend(raw, @intCast(@max(bits, 1)))) else @as(i128, raw);
                const tt = r.render(field_type, false, false);
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch @panic("oom") };
            }
            const p = std.enums.fromInt(ir.Prim, code) orelse return null;
            if (p == .boolean) {
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: bool = {s};\n", .{ name, if (raw != 0) "true" else "false" }) catch @panic("oom") };
            }
            if (p == .string) {
                const s = if (value.tag == .string or value.tag == .value) value.string orelse "" else "";
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = {s};\n", .{ name, stringLiteral(arena, s) }) catch @panic("oom") };
            }
            if (p == .r4 or p == .r8) {
                if (p == .r4) {
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: f32 = @bitCast(@as(u32, 0x{x}));\n", .{ name, @as(u32, @truncate(raw)) }) catch @panic("oom") };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: f64 = @bitCast(@as(u64, 0x{x}));\n", .{ name, raw }) catch @panic("oom") };
            }
        },
        else => {},
    }
    const msg = std.fmt.allocPrint(arena, "ns={s} unsupported constant value tag={s}", .{ r.cur_ns, @tagName(value.tag) }) catch "unsupported constant";
    statsConstWarn(db, raw_name, msg);
    return null;
}

/// ECMA-335 string constants are UTF-16LE; render them as a Zig UTF-8 string literal.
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
    db.diag.print(db.arena, "warning: constant {s} {s}\n", .{ raw_name, what }) catch {};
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

fn writeOut(arena: std.mem.Allocator, io: std.Io, out_dir: []const u8, rel_path: []const u8, data: []const u8) !void {
    const full = std.fmt.allocPrint(arena, "{s}/{s}", .{ out_dir, rel_path }) catch return error.OutOfMemory;
    if (std.mem.lastIndexOfScalar(u8, full, '/')) |slash| {
        try std.Io.Dir.cwd().createDirPath(io, full[0..slash]);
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
        const afr = db.fieldsOf(atd);
        var afi = afr.start;
        while (afi < afr.limit) : (afi += 1) {
            const af = db.rowAt(.Field, afi);
            if ((af.uint("attributes") & FIELD_ATTRIBUTE_LITERAL) == 0) continue;
            const anm = af.str("name");
            try avoid_names.put(arena, anm, {});
            try avoid_names.put(arena, try std.fmt.allocPrint(arena, "{s}_CONST", .{anm}), {});
        }
        const amr = db.methodsOf(atd);
        var ami = amr.start;
        while (ami < amr.limit) : (ami += 1) {
            try avoid_names.put(arena, db.rowAt(.MethodDef, ami).str("name"), {});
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
            const f = db.rowAt(.Field, fi);
            if ((f.uint("attributes") & FIELD_ATTRIBUTE_LITERAL) == 0) continue;
            const ft = f.typeNode("signature");
            const raw_name = f.str("name");
            var override: ?[]const u8 = null;
            if (type_names.contains(raw_name)) {
                override = try std.fmt.allocPrint(arena, "{s}_CONST", .{raw_name});
                stats.collisions += 1;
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
                        // The variants are public so that the layout assertions
                        // can name the exact declaration each prediction
                        // describes, and so a consumer can reach a specific
                        // architecture's declaration directly.
                        emitTypeBody(&r, db, td, "pub const ", vname, "", &body, stats);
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
            if ((m.uint("attributes") & METHOD_ATTRIBUTE_PINVOKE_IMPL) == 0) continue;
            const nm = m.str("name");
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
    ww(&file, arena, "//! NOTE: this file is autogenerated by win32zig from the pinned win32metadata IR; DO NOT MODIFY\n", .{});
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
            const rel = naming.relativeImport(arena, nsi.path.file_path, "src/zig.zig");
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
    ww(&file, arena, "//! NOTE: this file is autogenerated by win32zig from the pinned win32metadata IR; DO NOT MODIFY\n", .{});
    ww(&file, arena, "//! Import `win32` and reach every namespace through the tree, e.g. `win32.ui.windows_and_messaging`.\n", .{});
    for (db.namespaces, 0..) |nsi, idx| {
        _ = idx;
        if (nsi.path.segs.len != 1) continue;
        const nm = nsi.path.segs[0];
        const rel = naming.relativeImport(arena, "src/root.zig", nsi.path.file_path);
        ww(&file, arena, "pub const {s} = @import(\"{s}\");\n", .{ nm, rel });
    }
    ww(&file, arena, "pub const zig = @import(\"zig.zig\");\n", .{});

    // Compile every namespace's layout assertions. The root module is the only
    // place that can import them: an assertion file already imports the
    // declaration file it checks, so importing it from there would be a
    // cycle and Zig would skip the assertions.
    ww(&file, arena, "\ncomptime {{\n", .{});
    for (db.namespaces) |nsi| {
        const self_path = try layoutAssertionPath(arena, nsi.path.file_path);
        const rel = naming.relativeImport(arena, "src/root.zig", self_path);
        ww(&file, arena, "    _ = @import(\"{s}\");\n", .{rel});
    }
    ww(&file, arena, "}}\n", .{});

    try writeOut(arena, io, opts.out_dir, "src/root.zig", file.items);
}

// ---------------------------------------------------------------------------
// Layout self-verification.
//
// The generator predicts the size, alignment and field offsets of every
// generated record with the model in `layout.zig`. A prediction is only a
// hypothesis: the Zig compiler decides. Each prediction is written into
// `src/win32/<namespace>/_layout_assertions.zig` as a comptime assertion, so
// compiling the generated tree proves or disproves the model. A mismatch is a
// compile error in the published package, never a silent ABI defect.
//
// The assertions live in a separate file per namespace so the declaration
// files stay readable and the assertion file can be excluded from a
// size-sensitive distribution without touching the bindings.
// ---------------------------------------------------------------------------

/// The path of the assertion file that belongs to a declaration file.
///
/// Several namespaces can share one directory (`graphics.zig` and
/// `graphics/printing.zig` both live under `src/win32/graphics/`), so the
/// assertion file is named after the declaration file it checks.
fn layoutAssertionPath(arena: std.mem.Allocator, decl_file: []const u8) ![]const u8 {
    const dir = std.fs.path.dirname(decl_file) orelse "src";
    const base = std.fs.path.basename(decl_file);
    const stem = if (std.mem.endsWith(u8, base, ".zig")) base[0 .. base.len - 4] else base;
    return std.fmt.allocPrint(arena, "{s}/{s}_layout_assertions.zig", .{ dir, stem }) catch @panic("oom");
}

/// Collect the layout predictions for every record declared in a namespace.
fn collectLayoutAsserts(
    arena: std.mem.Allocator,
    db: *lower.Db,
    nsi: *const lower.NsInfo,
) ![]const LayoutAssert {
    var out: std.ArrayList(LayoutAssert) = .empty;
    // A name can map to several rows when the metadata declares
    // architecture-specific variants. Each variant is predicted separately.
    var groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
    var names: std.ArrayList([]const u8) = .empty;
    for (nsi.decl_types.items) |td| {
        if (db.kind[td] != .record) continue;
        const nm = db.short[td];
        const gop = try groups.getOrPut(arena, nm);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
            try names.append(arena, nm);
        }
        try gop.value_ptr.append(arena, td);
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);
    for (names.items) |nm| {
        const list = groups.get(nm).?.items;
        // A name with several rows is emitted as one declaration per
        // architecture variant plus a `switch` that selects between them. The
        // switch has no layout of its own, so each variant is asserted through
        // the variant's own declaration.
        const has_variants = list.len > 1;
        for (list) |td| {
            const bits = db.arch[td];
            const type_path = if (has_variants)
                try std.fmt.allocPrint(arena, "{s}__{s}", .{
                    naming.ident(arena, overrides.typeRename(nm)),
                    archSuffix(arena, bits),
                })
            else
                try qualifiedTypePath(arena, db, nsi, td);
            // A variant can cover several architectures, and x86_64 and aarch64
            // share a pointer width but not their nested declarations. Each
            // architecture is therefore predicted on its own.
            const arch_targets = [_]struct { bits: u8, pointer_bytes: u32 }{
                .{ .bits = lower.ARCH_X86, .pointer_bytes = 4 },
                .{ .bits = lower.ARCH_X64, .pointer_bytes = 8 },
                .{ .bits = lower.ARCH_ARM64, .pointer_bytes = 8 },
            };
            for (arch_targets) |at| {
                if ((bits & at.bits) == 0) continue;
                const prediction = layout.predictRecordFor(db, td, at.pointer_bytes, at.bits);
                out.append(arena, .{
                    .type_path = type_path,
                    .type_name = naming.ident(arena, overrides.typeRename(nm)),
                    .arch = at.bits,
                    .size = prediction.size,
                    .alignment = prediction.alignment,
                    .fields = prediction.fields,
                    .is_union = prediction.is_union,
                }) catch @panic("oom");
            }
        }
    }
    return out.items;
}

/// The path used to reach a type from its own namespace file.
///
/// Nested types are reached through their parent declaration, exactly the way
/// the declaration file spells them.
fn qualifiedTypePath(
    arena: std.mem.Allocator,
    db: *lower.Db,
    nsi: *const lower.NsInfo,
    td: u32,
) ![]const u8 {
    _ = nsi;
    var path: std.ArrayList(u8) = .empty;
    try path.appendSlice(arena, naming.ident(arena, overrides.typeRename(db.short[td])));
    var parent = db.parent[td];
    while (parent) |p| {
        const step = std.fmt.allocPrint(arena, ".{s}", .{
            naming.ident(arena, overrides.typeRename(db.emit_name[p])),
        }) catch @panic("oom");
        try path.insertSlice(arena, 0, step);
        parent = db.parent[p];
    }
    return path.items;
}

/// Write the layout assertions for one namespace.
fn emitLayoutAssertions(
    arena: std.mem.Allocator,
    io: std.Io,
    db: *lower.Db,
    nsi: *const lower.NsInfo,
    opts: Options,
) !void {
    const asserts = try collectLayoutAsserts(arena, db, nsi);

    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, spdx_header);
    ww(&file, arena, "//! NOTE: this file is autogenerated by win32zig from the pinned win32metadata IR; DO NOT MODIFY\n", .{});
    ww(&file, arena, "//! Comptime layout assertions for this namespace.\n", .{});
    ww(&file, arena, "//! The generator predicted these sizes, alignments and field offsets; the Zig\n", .{});
    ww(&file, arena, "//! compiler is the judge. A mismatch fails the build instead of shipping a\n", .{});
    ww(&file, arena, "//! binding whose layout disagrees with the Windows ABI.\n", .{});
    ww(&file, arena, "const std = @import(\"std\");\n", .{});
    ww(&file, arena, "const builtin = @import(\"builtin\");\n", .{});
    ww(&file, arena, "\n", .{});
    ww(&file, arena, "/// Report a layout disagreement between the generator's prediction and the\n", .{});
    ww(&file, arena, "/// Zig compiler's own layout of the generated declaration.\n", .{});
    ww(&file, arena, "fn layoutMessage(comptime kind: []const u8, comptime what: []const u8, comptime expected: usize, comptime actual: usize) []const u8 {{\n", .{});
    ww(&file, arena, "    return std.fmt.comptimePrint(\"layout {{s}} mismatch for {{s}}: generator predicted {{d}}, Zig computed {{d}}\", .{{ kind, what, expected, actual }});\n", .{});
    ww(&file, arena, "}}\n", .{});

    // Import the namespace module that holds these declarations. The layout
    // file lives next to it, so the import is a sibling-relative path.
    const self_path = try layoutAssertionPath(arena, nsi.path.file_path);
    const rel = naming.relativeImport(arena, self_path, nsi.path.file_path);
    ww(&file, arena, "const decls = @import(\"{s}\");\n", .{rel});
    ww(&file, arena, "\ncomptime {{\n", .{});
    ww(&file, arena, "    @setEvalBranchQuota({d});\n", .{asserts.len * 8 + 4096});
    for (asserts) |a| {
        // A prediction only holds for the architectures its variant covers.
        const guard = archGuard(arena, a.arch);
        if (guard.open.len != 0) ww(&file, arena, "    {s}\n", .{guard.open});
        ww(&file, arena, "    if (@sizeOf(decls.{s}) != {d}) @compileError(layoutMessage(\"size\", \"{s}\", {d}, @sizeOf(decls.{s})));\n", .{ a.type_path, a.size, a.type_path, a.size, a.type_path });
        ww(&file, arena, "    if (@alignOf(decls.{s}) != {d}) @compileError(layoutMessage(\"alignment\", \"{s}\", {d}, @alignOf(decls.{s})));\n", .{ a.type_path, a.alignment, a.type_path, a.alignment, a.type_path });
        // Zig has no `@offsetOf` for unions, so only the extent of a union is asserted.
        if (!a.is_union) {
            for (a.fields) |f| {
                ww(&file, arena, "    if (@offsetOf(decls.{s}, {s}) != {d}) @compileError(layoutMessage(\"offset\", \"{s}.{s}\", {d}, @offsetOf(decls.{s}, {s})));\n", .{ a.type_path, fieldLiteral(arena, f.name), f.offset, a.type_path, f.name, f.offset, a.type_path, fieldLiteral(arena, f.name) });
            }
        }
        if (guard.open.len != 0) ww(&file, arena, "    {s}\n", .{guard.close});
    }

    ww(&file, arena, "}}\n", .{});
    try writeOut(arena, io, opts.out_dir, self_path, file.items);
}


/// The architecture guard around one layout prediction.
const ArchGuard = struct {
    open: []const u8,
    close: []const u8,
};

/// Render a field name as a Zig string literal for use in `@offsetOf`.
///
/// `@offsetOf` needs the field name at compile time, so it is baked into the
/// generated source rather than passed through a runtime value.
fn fieldLiteral(arena: std.mem.Allocator, name: []const u8) []const u8 {
    return std.fmt.allocPrint(arena, "\"{s}\"", .{name}) catch @panic("oom");
}

/// Build the `if (switch ...) { ... }` guard for an architecture mask.
///
/// A prediction that covers every supported architecture needs no guard.
fn archGuard(arena: std.mem.Allocator, bits: u8) ArchGuard {
    if (bits == lower.ARCH_ALL) {
        return .{ .open = "", .close = "" };
    }
    var open: std.ArrayList(u8) = .empty;
    open.appendSlice(arena, "if (switch (builtin.target.cpu.arch) { ") catch @panic("oom");
    if (bits & lower.ARCH_X86 != 0) open.appendSlice(arena, ".x86 => true, ") catch @panic("oom");
    if (bits & lower.ARCH_X64 != 0) open.appendSlice(arena, ".x86_64 => true, ") catch @panic("oom");
    if (bits & lower.ARCH_ARM64 != 0) open.appendSlice(arena, ".aarch64 => true, ") catch @panic("oom");
    open.appendSlice(arena, "else => false }) {") catch @panic("oom");
    return .{ .open = open.items, .close = "}" };
}
// ---------------------------------------------------------------------------
// API inventory report.
// ---------------------------------------------------------------------------

const ApiDecl = struct {
    id: []const u8,
    kind: []const u8,
    namespace: []const u8,
    name: []const u8,
    signature: []const u8,
    arch: []const u8,
    variants: []const ApiVariant,
};

const ApiVariant = struct { arch: []const u8, signature: []const u8 };

fn typeSig(db: *const lower.Db, t: *const ir.Type) []const u8 {
    const arena = db.arena;
    return switch (t.*) {
        .primitive => |p| std.fmt.allocPrint(arena, "{s}", .{zigtype.primText(p.code)}) catch @panic("oom"),
        .typedef, .typeref, .typespec => blk: {
            const n = db.bundle.nameOfType(t);
            break :blk std.fmt.allocPrint(arena, "{s}.{s}", .{ n.ns, n.name }) catch @panic("oom");
        },
        .modified => |m| typeSig(db, m.unmodified),
        .pointer => |p| std.fmt.allocPrint(arena, "*{s}", .{typeSig(db, p)}) catch @panic("oom"),
        .byref => |p| std.fmt.allocPrint(arena, "*{s}", .{typeSig(db, p)}) catch @panic("oom"),
        .szarray => |p| std.fmt.allocPrint(arena, "[*]{s}", .{typeSig(db, p)}) catch @panic("oom"),
        .pinned => |p| typeSig(db, p),
        .array => |a| std.fmt.allocPrint(arena, "[{d}]{s}", .{ if (a.sizes.len > 0) a.sizes[0] else 1, typeSig(db, a.element) }) catch @panic("oom"),
        .genericInst => |g| blk: {
            var out: std.ArrayList(u8) = .empty;
            out.appendSlice(arena, typeSig(db, g.generic)) catch @panic("oom");
            out.append(arena, '<') catch @panic("oom");
            for (g.arguments, 0..) |a, i| {
                if (i > 0) out.append(arena, ',') catch @panic("oom");
                out.appendSlice(arena, typeSig(db, a)) catch @panic("oom");
            }
            out.append(arena, '>') catch @panic("oom");
            break :blk out.items;
        },
        .genericTypeParam => |i| std.fmt.allocPrint(arena, "T{d}", .{i}) catch @panic("oom"),
        .genericMethodParam => |i| std.fmt.allocPrint(arena, "M{d}", .{i}) catch @panic("oom"),
        .functionPointer => |m| methodSigText(db, &m),
        .serializedType => |n| n,
        .systemType => "System.Type",
    };
}

fn methodSigText(db: *const lower.Db, m: *const ir.MethodSig) []const u8 {
    const arena = db.arena;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "fn(") catch @panic("oom");
    for (m.parameter_types, 0..) |p, i| {
        if (i > 0) out.append(arena, ',') catch @panic("oom");
        out.appendSlice(arena, typeSig(db, p)) catch @panic("oom");
    }
    out.print(arena, ")->{s};callconv={s}/{d};projected={s}", .{
        typeSig(db, m.return_type),         m.calling_convention_name, m.calling_convention,
        overrides.callconvFromMethodSig(m),
    }) catch @panic("oom");
    return out.items;
}

fn enumSignature(db: *lower.Db, td: u32) []const u8 {
    const arena = db.arena;
    const info = enumInfoFor(db, td) catch |err| {
        recordEnumFailure(db, td, err);
        return "enum;error=invalid-underlying-type";
    };
    var out: std.ArrayList(u8) = .empty;
    if (info.packed_flags) {
        out.print(arena, "packed(u{d}){{", .{info.bits}) catch @panic("oom");
    } else {
        out.print(arena, "enum({s}){{", .{enumTag(arena, info.bits, info.signed)}) catch @panic("oom");
    }
    for (info.members, 0..) |m, i| {
        if (i > 0) out.append(arena, ',') catch @panic("oom");
        out.print(arena, "{s}={d}", .{ m.name, m.value }) catch @panic("oom");
    }
    out.append(arena, '}') catch @panic("oom");
    return out.items;
}

fn declarationSignature(db: *lower.Db, td: u32) []const u8 {
    const arena = db.arena;
    return switch (db.kind[td]) {
        .enum_ => enumSignature(db, td),
        .handle => "handle",
        .typedef_alias => blk: {
            const u = typedefUnderlying(db, td) orelse break :blk "alias(void)";
            break :blk std.fmt.allocPrint(arena, "alias({s})", .{typeSig(db, u)}) catch @panic("oom");
        },
        .delegate => blk: {
            var cc: []const u8 = "Winapi/3";
            if (db.attrs.find(@backingInt(ir.Table.TypeDef), td, "UnmanagedFunctionPointer")) |a| {
                if (a.fixed.len > 0) cc = std.fmt.allocPrint(arena, "UnmanagedFunctionPointer/{d}", .{a.fixed[0].asUint()}) catch @panic("oom");
            }
            const mr = db.methodsOf(td);
            var mi = mr.start;
            while (mi < mr.limit) : (mi += 1) {
                const m = db.bundle.row(.MethodDef, mi);
                if (std.mem.eql(u8, m.str("name"), "Invoke")) {
                    const sig = m.methodSig("signature");
                    break :blk std.fmt.allocPrint(arena, "{s};delegate-callconv={s};projected={s}", .{
                        methodSigText(db, &sig), cc, delegateCallconv(db, td),
                    }) catch @panic("oom");
                }
            }
            break :blk std.fmt.allocPrint(arena, "fn();callconv={s};projected={s}", .{ cc, delegateCallconv(db, td) }) catch @panic("oom");
        },
        .record => blk: {
            var out: std.ArrayList(u8) = .empty;
            const explicit = (db.rowAt(.TypeDef, td).uint("attributes") & TYPE_ATTRIBUTE_EXPLICIT_LAYOUT) != 0;
            var has_offsets = false;
            const fr = db.fieldsOf(td);
            var fi0 = fr.start;
            while (fi0 < fr.limit) : (fi0 += 1) has_offsets = has_offsets or db.field_offsets.contains(fi0);
            const is_union = explicit or has_offsets;
            const pack = db.pack_map.get(td);
            const alignment = recordAlign(db, td, 0);
            out.print(arena, "extern {s};layout={s};pack={s};union={s};align={d};alignmentSource={s};fields{{", .{
                if (is_union) "union" else "struct",                                                     if (explicit) "explicit" else "sequential",
                if (pack) |p| std.fmt.allocPrint(arena, "{d}", .{p}) catch @panic("oom") else "default", if (is_union) "true" else "false",
                alignment,                                                                               if (overrides.recordAlignment(db.ns[td], db.short[td]) != null) "audited-sdk" else "metadata",
            }) catch @panic("oom");
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = db.bundle.row(.Field, fi);
                if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
                if (db.field_offsets.get(fi)) |off| {
                    out.print(arena, "{s}:{s}@{d},", .{ f.str("name"), typeSig(db, f.typeNode("signature")), off }) catch @panic("oom");
                } else {
                    out.print(arena, "{s}:{s},", .{ f.str("name"), typeSig(db, f.typeNode("signature")) }) catch @panic("oom");
                }
            }
            for (db.children[td]) |kid| out.print(arena, "nested:{s}:{s},", .{ db.short[kid], declarationSignature(db, kid) }) catch @panic("oom");
            out.append(arena, '}') catch @panic("oom");
            break :blk out.items;
        },
        .com => blk: {
            var out: std.ArrayList(u8) = .empty;
            out.appendSlice(arena, "com;representation=optional-pointer;callconv=per-method;projected=per-method;vtable{") catch @panic("oom");
            if (db.iface_base.get(td)) |bn| out.print(arena, "base:{s}.{s},", .{ bn.ns, bn.name }) catch @panic("oom");
            const mr = db.methodsOf(td);
            var mi = mr.start;
            while (mi < mr.limit) : (mi += 1) {
                const m = db.bundle.row(.MethodDef, mi);
                const mn = m.str("name");
                if (mn.len == 0 or mn[0] == '.') continue;
                const sig = m.methodSig("signature");
                out.print(arena, "{s}:{s};callconv={s}/{d};projected={s},", .{
                    mn,                            methodSigText(db, &sig), sig.calling_convention_name, sig.calling_convention,
                    comCallconv(db, td, mn, &sig),
                }) catch @panic("oom");
            }
            out.appendSlice(arena, "}}") catch @panic("oom");
            break :blk out.items;
        },
        .skip => "skipped",
    };
}

fn delegateCallconv(db: *lower.Db, td: u32) []const u8 {
    if (db.attrs.find(@backingInt(ir.Table.TypeDef), td, "UnmanagedFunctionPointer")) |a| {
        if (a.fixed.len > 0) return overrides.callconvFromUnmanagedAttr(a.fixed[0].asUint());
    }
    return ".winapi";
}

fn aggregateSignature(arena: std.mem.Allocator, variants: []const ApiVariant) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "variants{") catch @panic("oom");
    for (variants, 0..) |v, i| {
        if (i > 0) out.append(arena, '|') catch @panic("oom");
        out.print(arena, "arch={s};{s}", .{ v.arch, v.signature }) catch @panic("oom");
    }
    out.append(arena, '}') catch @panic("oom");
    return out.items;
}

fn makeVariants(db: *lower.Db, rows: []const u32, comptime kind: enum { type, function, constant }) ![]const ApiVariant {
    var list: std.ArrayList(ApiVariant) = .empty;
    for (rows) |row| {
        const mask = switch (kind) {
            .type => db.arch[row],
            .function => db.archOfMethod(row),
            .constant => lower.ARCH_ALL,
        };
        const sig = switch (kind) {
            .type => declarationSignature(db, row),
            .function => blk: {
                const m = db.rowAt(.MethodDef, row);
                const im = db.rowAt(.ImplMap, db.impl_map.get(row).?);
                const raw: u3 = @intCast(im.uint("attributes") & 7);
                break :blk std.fmt.allocPrint(db.arena, "{s};import={s}/{s};callconv=ImplMap/{d};projected={s}", .{
                    methodSigText(db, &m.methodSig("signature")),                                                                   im.str("importName"),
                    if (db.bundle.globalHandle(im.handle("importScope"))) |sid| db.bundle.row(.ModuleRef, sid).str("name") else "", raw,
                    overrides.callconvFromImplMap(raw),
                }) catch @panic("oom");
            },
            .constant => blk: {
                const f = db.rowAt(.Field, row);
                const c = db.rowAt(.Constant, db.const_map.get(md.parentKey(@backingInt(ir.Table.Field), row)).?);
                const v = c.valueNode("value");
                break :blk std.fmt.allocPrint(db.arena, "{s}={d};valueKind={s};width={d};signed={s}", .{
                    typeSig(db, f.typeNode("signature")),           md.constUnsigned(v), @tagName(v.tag), constWidthBits(v, 32),
                    if (constSigned(v, false)) "true" else "false",
                }) catch @panic("oom");
            },
        };
        const arch = try std.fmt.allocPrint(db.arena, "{d}", .{mask});
        var found = false;
        for (list.items) |*existing| {
            if (std.mem.eql(u8, existing.arch, arch) and std.mem.eql(u8, existing.signature, sig)) {
                found = true;
                break;
            }
        }
        if (!found) try list.append(db.arena, .{ .arch = arch, .signature = sig });
    }
    std.mem.sort(ApiVariant, list.items, {}, struct {
        fn less(_: void, a: ApiVariant, b: ApiVariant) bool {
            const an = std.fmt.parseInt(u8, a.arch, 10) catch 0;
            const bn = std.fmt.parseInt(u8, b.arch, 10) catch 0;
            return if (an == bn) std.mem.lessThan(u8, a.signature, b.signature) else an < bn;
        }
    }.less);
    return list.items;
}

fn jsonString(arena: std.mem.Allocator, s: []const u8) []const u8 {
    return std.fmt.allocPrint(arena, "\"{s}\"", .{zigStringInner(arena, s)}) catch @panic("oom");
}

fn buildApiDecls(db: *lower.Db) ![]ApiDecl {
    const arena = db.arena;
    var list: std.ArrayList(ApiDecl) = .empty;
    for (db.namespaces) |nsi| {
        var names: std.ArrayList([]const u8) = .empty;
        var groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
        for (nsi.decl_types.items) |td| {
            const nm = overrides.typeRename(db.short[td]);
            const gop = try groups.getOrPut(arena, nm);
            if (!gop.found_existing) {
                gop.value_ptr.* = .empty;
                try names.append(arena, nm);
            }
            try gop.value_ptr.append(arena, td);
        }
        for (names.items) |nm| {
            const group = groups.get(nm).?.items;
            var mask: u8 = 0;
            for (group) |td| mask |= db.arch[td];
            const kind: []const u8 = switch (db.kind[group[0]]) {
                .enum_ => "enum",
                .record => "record",
                .com => "com",
                .delegate => "delegate",
                .handle => "handle",
                .typedef_alias => "alias",
                .skip => continue,
            };
            const id = try std.fmt.allocPrint(arena, "{s}:{s}:{s}", .{ kind, nsi.full, nm });
            const variants = try makeVariants(db, group, .type);
            try list.append(arena, .{
                .id = id,
                .kind = kind,
                .namespace = nsi.full,
                .name = nm,
                .signature = aggregateSignature(arena, variants),
                .arch = try std.fmt.allocPrint(arena, "{d}", .{mask}),
                .variants = variants,
            });
        }

        if (nsi.apis_td) |atd| {
            const fr = db.fieldsOf(atd);
            var const_groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
            var const_names: std.ArrayList([]const u8) = .empty;
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = db.bundle.row(.Field, fi);
                if ((f.uint("attributes") & FIELD_ATTRIBUTE_LITERAL) == 0) continue;
                const raw_name = f.str("name");
                const cidx = db.const_map.get(md.parentKey(@backingInt(ir.Table.Field), fi)) orelse continue;
                const c = db.bundle.row(.Constant, cidx);
                const value = c.valueNode("value");
                _ = value;
                const gop = try const_groups.getOrPut(arena, raw_name);
                if (!gop.found_existing) {
                    gop.value_ptr.* = .empty;
                    try const_names.append(arena, raw_name);
                }
                try gop.value_ptr.append(arena, fi);
            }
            for (const_names.items) |raw_name| {
                const variants = try makeVariants(db, const_groups.get(raw_name).?.items, .constant);
                try list.append(arena, .{ .id = try std.fmt.allocPrint(arena, "constant:{s}:{s}", .{ nsi.full, raw_name }), .kind = "constant", .namespace = nsi.full, .name = raw_name, .signature = aggregateSignature(arena, variants), .arch = "7", .variants = variants });
            }
            const mr = db.methodsOf(atd);
            var fn_groups: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{};
            var fn_names: std.ArrayList([]const u8) = .empty;
            var mi = mr.start;
            while (mi < mr.limit) : (mi += 1) {
                const m = db.bundle.row(.MethodDef, mi);
                if ((m.uint("attributes") & METHOD_ATTRIBUTE_PINVOKE_IMPL) == 0) continue;
                if (!db.impl_map.contains(mi)) continue;
                const nm = m.str("name");
                const gop = try fn_groups.getOrPut(arena, nm);
                if (!gop.found_existing) {
                    gop.value_ptr.* = .empty;
                    try fn_names.append(arena, nm);
                }
                try gop.value_ptr.append(arena, mi);
            }
            for (fn_names.items) |nm| {
                const rows = fn_groups.get(nm).?.items;
                var mask: u8 = 0;
                for (rows) |row| mask |= db.archOfMethod(row);
                const variants = try makeVariants(db, rows, .function);
                try list.append(arena, .{ .id = try std.fmt.allocPrint(arena, "function:{s}:{s}", .{ nsi.full, nm }), .kind = "function", .namespace = nsi.full, .name = nm, .signature = aggregateSignature(arena, variants), .arch = try std.fmt.allocPrint(arena, "{d}", .{mask}), .variants = variants });
            }
        }
    }
    std.mem.sort(ApiDecl, list.items, {}, struct {
        fn less(_: void, a: ApiDecl, b: ApiDecl) bool {
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.less);
    return list.items;
}

fn writeApiReport(arena: std.mem.Allocator, io: std.Io, path: []const u8, db: *lower.Db) !void {
    const decls = try buildApiDecls(db);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "{\"schemaVersion\":2,\"declarations\":[");
    for (decls, 0..) |d, i| {
        if (i > 0) try out.append(arena, ',');
        try out.appendSlice(arena, "{\"id\":");
        try out.appendSlice(arena, jsonString(arena, d.id));
        try out.appendSlice(arena, ",\"kind\":");
        try out.appendSlice(arena, jsonString(arena, d.kind));
        try out.appendSlice(arena, ",\"namespace\":");
        try out.appendSlice(arena, jsonString(arena, d.namespace));
        try out.appendSlice(arena, ",\"name\":");
        try out.appendSlice(arena, jsonString(arena, d.name));
        try out.appendSlice(arena, ",\"signature\":");
        try out.appendSlice(arena, jsonString(arena, d.signature));
        try out.appendSlice(arena, ",\"arch\":");
        try out.appendSlice(arena, jsonString(arena, d.arch));
        try out.appendSlice(arena, ",\"variants\":[");
        for (d.variants, 0..) |v, vi| {
            if (vi > 0) try out.append(arena, ',');
            try out.appendSlice(arena, "{\"arch\":");
            try out.appendSlice(arena, jsonString(arena, v.arch));
            try out.appendSlice(arena, ",\"signature\":");
            try out.appendSlice(arena, jsonString(arena, v.signature));
            try out.append(arena, '}');
        }
        try out.append(arena, ']');
        try out.append(arena, '}');
    }
    try out.appendSlice(arena, "]}\n");
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| try std.Io.Dir.cwd().createDirPath(io, path[0..slash]);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

fn writeGenerationReport(arena: std.mem.Allocator, io: std.Io, path: []const u8, db: *lower.Db, stats: Stats) !void {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "{{\"namespaces\":{d},\"enums\":{d},\"records\":{d},\"coms\":{d},\"delegates\":{d},\"handles\":{d},\"aliases\":{d},\"functions\":{d},\"constants\":{d},\"archVariants\":{d},\"skippedTypes\":{d},\"collisions\":{d},\"warnings\":{d},\"attrDecodeFailures\":{d},\"unresolvedNamedTypes\":{d},\"diagnostics\":{s}}}\n", .{
        db.namespaces.len, stats.enums, stats.records, stats.coms, stats.delegates,
        stats.handles, stats.aliases, stats.functions, stats.constants,
        stats.arch_variants, stats.skipped_types, stats.collisions, stats.warnings,
        db.attrs.failed, db.failures, jsonString(arena, db.diag.items),
    });
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| try std.Io.Dir.cwd().createDirPath(io, path[0..slash]);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

pub const EmitResult = struct {
    stats: Stats,
};

pub fn generate(arena: std.mem.Allocator, io: std.Io, db: *lower.Db, opts: Options) !Stats {
    var stats: Stats = .{};
    const src_dir = try std.fmt.allocPrint(arena, "{s}/src", .{opts.out_dir});
    const win32_dir = try std.fmt.allocPrint(arena, "{s}/win32", .{src_dir});
    std.Io.Dir.cwd().deleteTree(io, win32_dir) catch {};
    for (0..db.bundle.count(.TypeDef)) |i| {
        if (db.parent[i] == null and db.kind[i] == .skip) stats.skipped_types += 1;
    }
    // Packing annotations must be valid on every supported target. Use the
    // smallest pointer width while deciding whether an explicit align is needed;
    // omitting it when safe preserves each target's natural (larger) alignment.
    const saved_pointer_bytes = db.pointer_bytes;
    defer db.pointer_bytes = saved_pointer_bytes;
    db.pointer_bytes = 4;
    for (db.namespaces) |*nsi| {
        try emitNamespace(arena, io, db, nsi, opts, &stats);
        try emitLayoutAssertions(arena, io, db, nsi, opts);
    }
    try emitRoot(arena, io, db, opts);

    // Pure Zig library tree only: no build files, docs, license, or in-tree reports.
    const runtime = try std.Io.Dir.cwd().readFileAlloc(io, opts.runtime_file, arena, .unlimited);
    try writeOut(arena, io, opts.out_dir, "src/zig.zig", runtime);

    if (opts.api_report) |path| try writeApiReport(arena, io, path, db);
    if (opts.generation_report) |path| try writeGenerationReport(arena, io, path, db, stats);
    if (db.failures != 0) return error.UnresolvedNamedType;
    return stats;
}
