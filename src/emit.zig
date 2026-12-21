// SPDX-License-Identifier: ISC
const std = @import("std");
const oom = @import("oom.zig");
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
    abi_manifest: ?[]const u8 = null,
    runtime_file: []const u8 = "runtime/zig.zig",
    macros_file: []const u8 = "runtime/macros.zig",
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
    buf.print(arena, fmt, args) catch oom.fail();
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
    if (!supported) recordAbiFailure(db, "COM method", std.fmt.allocPrint(db.arena, "{s}.{s}", .{ db.full[td], method }) catch oom.fail(), name);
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
    if (bits & lower.ARCH_X86 != 0) out.appendSlice(arena, "x86") catch oom.fail();
    if (bits & lower.ARCH_X64 != 0) {
        if (out.items.len > 0) out.append(arena, '_') catch oom.fail();
        out.appendSlice(arena, "x64") catch oom.fail();
    }
    if (bits & lower.ARCH_ARM64 != 0) {
        if (out.items.len > 0) out.append(arena, '_') catch oom.fail();
        out.appendSlice(arena, "arm64") catch oom.fail();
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
        const uint_name = std.fmt.allocPrint(arena, "u{d}", .{info.bits}) catch oom.fail();
        ww(buf, arena, "{s}    pub fn toInt(self: @This()) {s} {{ return @bitCast(self); }}\n", .{ indent, uint_name });
        ww(buf, arena, "{s}    pub fn fromInt(value: {s}) @This() {{ return @bitCast(value); }}\n", .{ indent, uint_name });
        ww(buf, arena, "{s}    pub fn unionWith(self: @This(), other: @This()) @This() {{ return fromInt(self.toInt() | other.toInt()); }}\n", .{indent});
        ww(buf, arena, "{s}    pub fn contains(self: @This(), flags: @This()) bool {{ return (self.toInt() & flags.toInt()) == flags.toInt(); }}\n", .{indent});
        ww(buf, arena, "{s}}};\n", .{indent});
        return;
    }
    ww(buf, arena, "{s}{s}{s} = enum({s}) {{\n", .{ indent, prefix, name, enumTag(arena, info.bits, info.signed) });
    var first_by_val: std.AutoHashMapUnmanaged(i128, []const u8) = .{};
    var dup_lines: std.ArrayList([]const u8) = .empty;
    for (info.members) |m| {
        if (first_by_val.get(m.value)) |first| {
            dup_lines.append(arena, std.fmt.allocPrint(arena, "{s}    pub const {s} = @This().{s};\n", .{ indent, naming.ident(arena, m.name), naming.ident(arena, first) }) catch oom.fail()) catch oom.fail();
            continue;
        }
        first_by_val.put(arena, m.value, m.name) catch oom.fail();
        ww(buf, arena, "{s}    {s} = {d},\n", .{ indent, naming.ident(arena, m.name), m.value });
    }
    for (dup_lines.items) |line| buf.appendSlice(arena, line) catch oom.fail();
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

    const deep = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch oom.fail();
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
        if (i > 0) out.appendSlice(arena, ", ") catch oom.fail();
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
        out.print(arena, "{s}: {s}", .{ fixed_name, text }) catch oom.fail();
    }
    const ret = r.render(ms.return_type, false, false);
    if (ms.vararg()) {
        if (ms.parameter_types.len > 0) out.appendSlice(arena, ", ...") catch oom.fail() else out.appendSlice(arena, "...") catch oom.fail();
    }
    ww(buf, arena, "{s}{s}{s} = *const fn({s}) callconv({s}) {s};\n", .{ indent, prefix, name, out.items, cc, ret });
}

fn uniqueParamName(arena: std.mem.Allocator, raw: []const u8, seq: u32, used: *std.StringHashMapUnmanaged(void), avoid: ?[]const u8, avoid_names: ?*const std.StringHashMapUnmanaged(void)) []const u8 {
    var base: []const u8 = raw;
    if (base.len == 0 or !naming.isPlainIdent(base)) {
        base = std.fmt.allocPrint(arena, "arg{d}", .{seq - 1}) catch oom.fail();
    }
    if (std.mem.eql(u8, base, "self")) base = "self_arg";
    if (avoid) |av| {
        if (std.mem.eql(u8, base, av)) base = std.fmt.allocPrint(arena, "{s}_arg", .{base}) catch oom.fail();
    }
    if (avoid_names) |av| {
        if (av.contains(base)) base = std.fmt.allocPrint(arena, "{s}_arg", .{base}) catch oom.fail();
    }
    var candidate = base;
    var n: u32 = 1;
    while (used.contains(candidate) or (avoid_names != null and avoid_names.?.contains(candidate))) : (n += 1) {
        candidate = std.fmt.allocPrint(arena, "{s}_{d}", .{ base, n }) catch oom.fail();
    }
    used.put(arena, candidate, {}) catch oom.fail();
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
    return std.fmt.allocPrint(arena, "{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ d1, d2, d3, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7] }) catch oom.fail();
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
    const inner = std.fmt.allocPrint(arena, "{s}    ", .{indent}) catch oom.fail();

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
            while (used_m.contains(cand)) : (n += 1) cand = std.fmt.allocPrint(arena, "{s}_{d}", .{ raw0, n }) catch oom.fail();
            used_m.put(arena, cand, {}) catch oom.fail();
            zig_method_names.put(arena, @intCast(mi0), naming.ident(arena, cand)) catch oom.fail();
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
        while (ait.next()) |k| com_avoid.put(arena, k.*, {}) catch oom.fail();
    }
    {
        var mi2 = mr.start;
        while (mi2 < mr.limit) : (mi2 += 1) {
            const raw2 = db.rowAt(.MethodDef, mi2).str("name");
            if (raw2.len > 0) com_avoid.put(arena, raw2, {}) catch oom.fail();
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
            params.print(arena, ", {s}: {s}", .{ fixed_name, text }) catch oom.fail();
            args.print(arena, ", {s}", .{fixed_name}) catch oom.fail();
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
    // The calling convention lives in bits 8..10 of the ImplMap attribute
    // word. The low bits hold the character set and other flags, so reading
    // them would mislabel every exported function as cdecl.
    const cc_raw = overrides.implMapCallconv(im.uint("attributes"));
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
            types_only.appendSlice(arena, ", ") catch oom.fail();
        }
        types_only.appendSlice(arena, text) catch oom.fail();
        const fixed_name = uniqueParamName(arena, pname, seq, &used, mname_raw, r.avoid);
        params.print(arena, "{s}: {s}", .{ fixed_name, text }) catch oom.fail();
        if (i + 1 < ms.parameter_types.len) params.appendSlice(arena, ", ") catch oom.fail();
    }
    if (ms.vararg()) {
        if (ms.parameter_types.len > 0) {
            params.appendSlice(arena, ", ...") catch oom.fail();
            types_only.appendSlice(arena, ", ...") catch oom.fail();
        } else {
            params.appendSlice(arena, "...") catch oom.fail();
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
    for (name) |c| out.append(arena, std.ascii.toLower(c)) catch oom.fail();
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
    return std.fmt.allocPrint(arena, "\"{s}\"", .{zigStringInner(arena, s)}) catch oom.fail();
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
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.Guid.initString({s});\n", .{ name, stringLiteral(arena, gs.?) }) catch oom.fail() };
                }
                if (reg.kind != .native) {
                    r.uses_runtime = true;
                    const ty: []const u8 = if (reg.kind == .string_u8) "[*:0]align(1) const u8" else "[*:0]align(1) const u16";
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ty }) catch oom.fail() };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ty, sv }) catch oom.fail() };
                }
                if (std.mem.startsWith(u8, reg.text, "zig.")) r.uses_runtime = true;
                if (reg.optional) {
                    r.uses_runtime = true;
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, reg.text }) catch oom.fail() };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, reg.text, sv }) catch oom.fail() };
                }
                const signed = std.mem.eql(u8, reg.text, "i32") or std.mem.eql(u8, reg.text, "i16") or std.mem.eql(u8, reg.text, "isize") or std.mem.eql(u8, reg.text, "zig.HRESULT") or constSigned(value, false);
                const lit: i128 = if (signed) @as(i128, signExtend(raw, @intCast(@max(bits, 1)))) else @as(i128, raw);
                if (std.mem.eql(u8, reg.text, "std.os.windows.NTSTATUS")) {
                    const raw_u32: u32 = @truncate(raw);
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, reg.text, raw_u32 }) catch oom.fail() };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, reg.text, lit }) catch oom.fail() };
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
                if (info.packed_flags) {
                    const uint_name = std.fmt.allocPrint(arena, "u{d}", .{info.bits}) catch oom.fail();
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = {s}.fromInt(@as({s}, {d}));\n", .{ name, eq, uint_name, raw }) catch oom.fail() };
                }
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
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = {s}.{s};\n", .{ name, eq, naming.ident(arena, mn) }) catch oom.fail() };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = @enumFromInt({d});\n", .{ name, eq, val }) catch oom.fail() };
            }
            if (cands.len > 0) {
                const td = cands[0];
                if (db.kind[td] == .handle) {
                    r.uses_runtime = true;
                    const ht = r.namedRef(n.ns, n.name);
                    if (raw == 0) return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, ht }) catch oom.fail() };
                    const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, ht, sv }) catch oom.fail() };
                }
                if (db.kind[td] == .typedef_alias) {
                    if (typedefUnderlying(db, td)) |u| {
                        const uu = unwrapCmod(u);
                        if (uu.* == .primitive) {
                            if (primIntInfo(uu.primitive.code)) |ii| {
                                const lit: i128 = if (ii.signed) signExtend(raw, @intCast(@max(bits, 1))) else raw;
                                const tt = r.namedRef(n.ns, n.name);
                                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch oom.fail() };
                            }
                        }
                        // Explicitly projected typedef aliases (HTREEITEM and
                        // similar NativeTypedefs) use typedConst so pointer-sized
                        // or opaque-backed values keep their declared type.
                        const tt = r.namedRef(n.ns, n.name);
                        r.uses_runtime = true;
                        const sv: i64 = signExtend(raw, @intCast(@max(bits, 1)));
                        if (raw == 0 and std.mem.startsWith(u8, tt, "?")) {
                            return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: ?{s} = null;\n", .{ name, tt[1..] }) catch oom.fail() };
                        }
                        return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = zig.typedConst({s}, @as(i64, {d}));\n", .{ name, tt, sv }) catch oom.fail() };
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
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: {s} = {d};\n", .{ name, tt, lit }) catch oom.fail() };
            }
            const p = std.enums.fromInt(ir.Prim, code) orelse return null;
            if (p == .boolean) {
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: bool = {s};\n", .{ name, if (raw != 0) "true" else "false" }) catch oom.fail() };
            }
            if (p == .string) {
                const s = if (value.tag == .string or value.tag == .value) value.string orelse "" else "";
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s} = {s};\n", .{ name, stringLiteral(arena, s) }) catch oom.fail() };
            }
            if (p == .r4 or p == .r8) {
                if (p == .r4) {
                    return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: f32 = @bitCast(@as(u32, 0x{x}));\n", .{ name, @as(u32, @truncate(raw)) }) catch oom.fail() };
                }
                return .{ .name = name, .raw_name = raw_name, .key = key, .code = std.fmt.allocPrint(arena, "pub const {s}: f64 = @bitCast(@as(u64, 0x{x}));\n", .{ name, raw }) catch oom.fail() };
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
        utf8.appendSlice(arena, buf[0..n]) catch oom.fail();
    }
    while (utf8.items.len > 0 and utf8.items[utf8.items.len - 1] == 0) _ = utf8.pop();
    var out: std.ArrayList(u8) = .empty;
    out.append(arena, '"') catch oom.fail();
    for (utf8.items) |c| {
        switch (c) {
            '"' => out.appendSlice(arena, "\\\"") catch oom.fail(),
            '\\' => out.appendSlice(arena, "\\\\") catch oom.fail(),
            '\n' => out.appendSlice(arena, "\\n") catch oom.fail(),
            '\r' => out.appendSlice(arena, "\\r") catch oom.fail(),
            '\t' => out.appendSlice(arena, "\\t") catch oom.fail(),
            else => {
                if (c < 0x20 or c == 0x7f) {
                    out.print(arena, "\\x{x:0>2}", .{c}) catch oom.fail();
                } else {
                    out.append(arena, c) catch oom.fail();
                }
            },
        }
    }
    out.append(arena, '"') catch oom.fail();
    return out.items;
}

fn statsConstWarn(db: *lower.Db, raw_name: []const u8, what: []const u8) void {
    db.diag.print(db.arena, "warning: constant {s} {s}\n", .{ raw_name, what }) catch {};
}

fn constLess(_: void, a: ConstLine, b: ConstLine) bool {
    return std.mem.lessThan(u8, a.raw_name, b.raw_name);
}

/// Re-render a constant under a different name.
///
/// The rendered line is a declaration, so the name is the only part that
/// changes. The name is located in the rendered text rather than re-derived
/// from the metadata, because the renderer already decided how this
/// particular constant is spelled.
fn renameConstantLine(arena: std.mem.Allocator, line: ConstLine, new_name: []const u8) ![]const u8 {
    const prefix = "pub const ";
    if (!std.mem.startsWith(u8, line.code, prefix)) return line.code;
    const rest = line.code[prefix.len..];
    // Find the end of the name: a plain identifier, or a quoted one.
    var end: usize = 0;
    if (rest.len > 0 and rest[0] == '@' and rest.len > 1 and rest[1] == '"') {
        var i: usize = 2;
        while (i < rest.len) : (i += 1) {
            if (rest[i] == '\\') {
                i += 1;
                continue;
            }
            if (rest[i] == '"') break;
        }
        end = @min(i + 1, rest.len);
    } else {
        while (end < rest.len and (std.ascii.isAlphanumeric(rest[end]) or rest[end] == '_')) : (end += 1) {}
    }
    return std.fmt.allocPrint(arena, "{s}{s}{s}", .{ prefix, naming.ident(arena, new_name), rest[end..] });
}

// ---------------------------------------------------------------------------
// File emission
// ---------------------------------------------------------------------------

const ImportEntry = struct { name: []const u8, rel: []const u8 };

fn zigStringInner(arena: std.mem.Allocator, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| switch (c) {
        '"' => out.appendSlice(arena, "\\\"") catch oom.fail(),
        '\\' => out.appendSlice(arena, "\\\\") catch oom.fail(),
        '\n' => out.appendSlice(arena, "\\n") catch oom.fail(),
        '\r' => out.appendSlice(arena, "\\r") catch oom.fail(),
        '\t' => out.appendSlice(arena, "\\t") catch oom.fail(),
        else => if (c < 0x20 or c == 0x7f) {
            out.print(arena, "\\x{x:0>2}", .{c}) catch oom.fail();
        } else {
            out.append(arena, c) catch oom.fail();
        },
    };
    return out.items;
}

/// Escape a string for a JSON document.
///
/// JSON has its own escape rules, and they are not Zig's. Zig writes a
/// control character as `\xNN`, which JSON does not accept: JSON requires
/// `\u00NN`. A name with a control character in it therefore produced a
/// report file that no JSON parser could read.
fn jsonStringInner(arena: std.mem.Allocator, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| switch (c) {
        '"' => out.appendSlice(arena, "\\\"") catch oom.fail(),
        '\\' => out.appendSlice(arena, "\\\\") catch oom.fail(),
        '\n' => out.appendSlice(arena, "\\n") catch oom.fail(),
        '\r' => out.appendSlice(arena, "\\r") catch oom.fail(),
        '\t' => out.appendSlice(arena, "\\t") catch oom.fail(),
        '\x08' => out.appendSlice(arena, "\\b") catch oom.fail(),
        '\x0c' => out.appendSlice(arena, "\\f") catch oom.fail(),
        else => if (c < 0x20) {
            // JSON has no short escape for the remaining control characters.
            out.print(arena, "\\u{x:0>4}", .{c}) catch oom.fail();
        } else {
            out.append(arena, c) catch oom.fail();
        },
    };
    return out.items;
}

// JSON has its own escape rules. Zig writes a control character as `\xNN`,
// which JSON does not accept, so a report containing one was not a valid
// JSON document.
test "the JSON escaper produces valid JSON escapes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("\\\"", jsonStringInner(arena, "\""));
    try std.testing.expectEqualStrings("\\\\", jsonStringInner(arena, "\\"));
    try std.testing.expectEqualStrings("\\n", jsonStringInner(arena, "\n"));
    try std.testing.expectEqualStrings("\\r", jsonStringInner(arena, "\r"));
    try std.testing.expectEqualStrings("\\t", jsonStringInner(arena, "\t"));
    try std.testing.expectEqualStrings("\\b", jsonStringInner(arena, "\x08"));
    try std.testing.expectEqualStrings("\\f", jsonStringInner(arena, "\x0c"));
    // The remaining control characters have no short escape in JSON.
    try std.testing.expectEqualStrings("\\u0001", jsonStringInner(arena, "\x01"));
    try std.testing.expectEqualStrings("\\u001f", jsonStringInner(arena, "\x1f"));
    // A printable character is left alone.
    try std.testing.expectEqualStrings("a", jsonStringInner(arena, "a"));

    // The result has to parse back as the original string.
    const escaped = jsonStringInner(arena, "a\"b\\c\nd\x01");
    const document = try std.fmt.allocPrint(arena, "\"{s}\"", .{escaped});
    const parsed = try std.json.parseFromSlice(std.json.Value, arena, document, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("a\"b\\c\nd\x01", parsed.value.string);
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
                const reason = std.fmt.allocPrint(arena, "renamed to {s} because a type already uses that name", .{override.?}) catch oom.fail();
                statsConstWarn(db, raw_name, reason);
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
                    // The name is already taken. Dropping the constant would
                    // silently remove a declaration from the binding, so the
                    // constant is renamed instead and the collision is
                    // reported. The renamed constant is still reachable and
                    // still in the API inventory.
                    var renamed: ?[]const u8 = null;
                    var suffix: u32 = 2;
                    while (renamed == null) {
                        const candidate = try std.fmt.allocPrint(arena, "{s}_CONST{d}", .{ line.raw_name, suffix });
                        if (!used_names.contains(candidate) and !std.mem.eql(u8, candidate, last_name)) {
                            renamed = candidate;
                        } else {
                            suffix += 1;
                        }
                    }
                    const final = renamed.?;
                    const reason = std.fmt.allocPrint(arena, "renamed to {s} because the name was already taken", .{final}) catch oom.fail();
                    statsConstWarn(db, line.raw_name, reason);
                    try used_names.put(arena, final, {});
                    try skip_bits.put(arena, final, 0);
                    try decl_names.append(arena, final);
                    last_name = final;
                    try body.appendSlice(arena, try renameConstantLine(arena, line, final));
                    stats.constants += 1;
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
    // The macro helpers cover the SDK vocabulary that has no metadata
    // representation, so they are reachable from the package root.
    ww(&file, arena, "pub const macros = @import(\"macros.zig\");\n", .{});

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
    return std.fmt.allocPrint(arena, "{s}/{s}_layout_assertions.zig", .{ dir, stem }) catch oom.fail();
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
                }) catch oom.fail();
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
        }) catch oom.fail();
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
/// generated source rather than passed through a runtime value. The literal
/// has to be escaped: a field name containing a quote or a backslash would
/// otherwise produce a generated file that does not compile.
fn fieldLiteral(arena: std.mem.Allocator, name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(arena, '"') catch oom.fail();
    for (name) |c| switch (c) {
        '"' => out.appendSlice(arena, "\\\"") catch oom.fail(),
        '\\' => out.appendSlice(arena, "\\\\") catch oom.fail(),
        '\n' => out.appendSlice(arena, "\\n") catch oom.fail(),
        '\r' => out.appendSlice(arena, "\\r") catch oom.fail(),
        '\t' => out.appendSlice(arena, "\\t") catch oom.fail(),
        else => if (c < 0x20 or c == 0x7f) {
            out.print(arena, "\\x{x:0>2}", .{c}) catch oom.fail();
        } else {
            out.append(arena, c) catch oom.fail();
        },
    };
    out.append(arena, '"') catch oom.fail();
    return out.items;
}

/// Build the `if (switch ...) { ... }` guard for an architecture mask.
///
/// A prediction that covers every supported architecture needs no guard.
fn archGuard(arena: std.mem.Allocator, bits: u8) ArchGuard {
    if (bits == lower.ARCH_ALL) {
        return .{ .open = "", .close = "" };
    }
    var open: std.ArrayList(u8) = .empty;
    open.appendSlice(arena, "if (switch (builtin.target.cpu.arch) { ") catch oom.fail();
    if (bits & lower.ARCH_X86 != 0) open.appendSlice(arena, ".x86 => true, ") catch oom.fail();
    if (bits & lower.ARCH_X64 != 0) open.appendSlice(arena, ".x86_64 => true, ") catch oom.fail();
    if (bits & lower.ARCH_ARM64 != 0) open.appendSlice(arena, ".aarch64 => true, ") catch oom.fail();
    open.appendSlice(arena, "else => false }) {") catch oom.fail();
    return .{ .open = open.items, .close = "}" };
}

// ---------------------------------------------------------------------------
// Exhaustive ABI manifest.
//
// The layout assertions emitted into the generated tree prove that the
// generator's model agrees with the Zig compiler. They do not compare the
// model with the Windows SDK, because the SDK is not part of the Zig build.
//
// This manifest closes that gap. It states, for every generated record and
// every architecture, the size, the alignment and the offset of every field,
// together with the C name the SDK is expected to use. The ABI check turns
// the manifest into C `_Static_assert`s and compiles them against the SDK
// headers, so the comparison covers every record instead of a curated sample.
//
// The manifest is a report, not a source of truth: the Zig compiler still
// decides the layout of the generated tree, and this file only records what
// the generator believes that layout is.
// ---------------------------------------------------------------------------

/// One field's predicted layout fact, as the manifest records it.
const AbiField = struct {
    /// The field name in the generated Zig declaration.
    name: []const u8,
    /// The field name the SDK declaration is expected to use.
    c_name: []const u8,
    /// Predicted byte offset of the field inside the record.
    offset: u32,
};

/// One record's predicted layout fact, as the manifest records it.
const AbiRecord = struct {
    /// The namespace the record is generated in. Several namespaces declare a
    /// record with the same short name and a different layout, so the name
    /// alone is not an identity.
    namespace: []const u8,
    /// The generated Zig declaration name, without any namespace prefix.
    name: []const u8,
    /// The C type name the SDK is expected to declare.
    c_name: []const u8,
    /// Architectures this prediction applies to.
    arch: u8,
    /// Predicted size in bytes.
    size: u32,
    /// Predicted alignment in bytes.
    alignment: u32,
    /// Predicted field offsets, in declaration order.
    fields: []const AbiField,
    /// True when the record is emitted as a union rather than a struct.
    is_union: bool,
};

/// Collect every record's predicted layout, for the exhaustive ABI check.
fn collectAbiRecords(arena: std.mem.Allocator, db: *lower.Db) ![]AbiRecord {
    var out: std.ArrayList(AbiRecord) = .empty;
    // A variant can cover several architectures, and x86_64 and aarch64 share
    // a pointer width but not their nested declarations, so each architecture
    // is predicted on its own.
    const arch_targets = [_]struct { bits: u8, pointer_bytes: u32 }{
        .{ .bits = lower.ARCH_X86, .pointer_bytes = 4 },
        .{ .bits = lower.ARCH_X64, .pointer_bytes = 8 },
        .{ .bits = lower.ARCH_ARM64, .pointer_bytes = 8 },
    };
    for (db.namespaces) |nsi| {
        // Grouping is per namespace, never global: `Color` exists in both
        // GdiPlus and ColorSystem with different layouts, and merging them
        // would assert one namespace's layout against the other's C type.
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
            for (list) |td| {
                const bits = db.arch[td];
                for (arch_targets) |at| {
                    if ((bits & at.bits) == 0) continue;
                    const prediction = layout.predictRecordFor(db, td, at.pointer_bytes, at.bits);
                    var fields: std.ArrayList(AbiField) = .empty;
                    for (prediction.fields) |f| {
                        try fields.append(arena, .{
                            .name = f.name,
                            // The SDK uses the metadata name for the field. The
                            // generator escapes identifiers only when Zig
                            // requires it, so the C name is the raw metadata name.
                            .c_name = f.name,
                            .offset = f.offset,
                        });
                    }
                    try out.append(arena, .{
                        .namespace = nsi.full,
                        .name = overrides.typeRename(nm),
                        .c_name = nm,
                        .arch = at.bits,
                        .size = prediction.size,
                        .alignment = prediction.alignment,
                        .fields = fields.items,
                        .is_union = prediction.is_union,
                    });
                }
            }
        }
    }
    return out.items;
}

/// One exported function's signature, as the manifest records it.
const AbiFunction = struct {
    /// The exported name, which is what a consumer writes.
    name: []const u8,
    /// The library the function is exported from.
    library: []const u8,
    /// The name the export carries, which can differ from the Zig identifier.
    import_name: []const u8,
    /// Architectures this signature applies to.
    arch: u8,
    /// The projected calling convention.
    convention: []const u8,
    /// The parameter types, in declaration order.
    parameter_types: []const []const u8,
    /// The return type.
    return_type: []const u8,
    /// The parameter types as the SDK spells them, so the check can compare
    /// against a C prototype rather than against a Zig type name.
    c_parameter_types: []const []const u8,
    /// The return type as the SDK spells it.
    c_return_type: []const u8,
};

/// Collect every exported function's signature, for the exhaustive ABI check.
fn collectAbiFunctions(arena: std.mem.Allocator, db: *lower.Db) ![]AbiFunction {
    var out: std.ArrayList(AbiFunction) = .empty;
    for (db.namespaces) |nsi| {
        const apis_td = nsi.apis_td orelse continue;
        const mr = db.methodsOf(apis_td);
        var mi = mr.start;
        while (mi < mr.limit) : (mi += 1) {
            const m = db.rowAt(.MethodDef, mi);
            if ((m.uint("attributes") & METHOD_ATTRIBUTE_PINVOKE_IMPL) == 0) continue;
            const im_idx = db.impl_map.get(mi) orelse continue;
            const im = db.rowAt(.ImplMap, im_idx);
            const module_name = if (db.bundle.globalHandle(im.handle("importScope"))) |sid|
                db.bundle.row(.ModuleRef, sid).str("name")
            else
                "";
            const sig = m.methodSig("signature");
            const raw = overrides.implMapCallconv(im.uint("attributes"));

            var params: std.ArrayList([]const u8) = .empty;
            for (sig.parameter_types) |p| {
                try params.append(arena, typeSig(db, p));
            }
            var c_params: std.ArrayList([]const u8) = .empty;
            for (sig.parameter_types) |p| {
                try c_params.append(arena, cTypeSig(db, p));
            }
            try out.append(arena, .{
                .name = m.str("name"),
                .library = libName(arena, module_name),
                .import_name = im.str("importName"),
                .arch = db.archOfMethod(mi),
                .convention = overrides.callconvFromImplMap(raw),
                .parameter_types = params.items,
                .return_type = typeSig(db, sig.return_type),
                .c_parameter_types = c_params.items,
                .c_return_type = cTypeSig(db, sig.return_type),
            });
        }
    }
    return out.items;
}

/// Write the exhaustive ABI manifest.
///
/// The manifest is JSON: one object listing every record's predicted layout,
/// in a stable order, so that it can be diffed between runs and compared
/// across metadata releases.
fn writeAbiManifest(arena: std.mem.Allocator, io: std.Io, path: []const u8, db: *lower.Db) !void {
    const records = try collectAbiRecords(arena, db);
    const functions = try collectAbiFunctions(arena, db);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "{\"schema\":\"win32zig-abi-manifest-v1\",\"records\":[");
    for (records, 0..) |r, i| {
        if (i > 0) try out.append(arena, ',');
        try out.appendSlice(arena, "{\"namespace\":");
        try out.appendSlice(arena, jsonString(arena, r.namespace));
        try out.appendSlice(arena, ",\"name\":");
        try out.appendSlice(arena, jsonString(arena, r.name));
        try out.appendSlice(arena, ",\"cName\":");
        try out.appendSlice(arena, jsonString(arena, r.c_name));
        out.print(arena, ",\"arch\":{d}", .{r.arch}) catch oom.fail();
        out.print(arena, ",\"size\":{d}", .{r.size}) catch oom.fail();
        out.print(arena, ",\"alignment\":{d}", .{r.alignment}) catch oom.fail();
        out.print(arena, ",\"isUnion\":{s}", .{if (r.is_union) "true" else "false"}) catch oom.fail();
        try out.appendSlice(arena, ",\"fields\":[");
        for (r.fields, 0..) |f, fi| {
            if (fi > 0) try out.append(arena, ',');
            try out.appendSlice(arena, "{\"name\":");
            try out.appendSlice(arena, jsonString(arena, f.name));
            try out.appendSlice(arena, ",\"cName\":");
            try out.appendSlice(arena, jsonString(arena, f.c_name));
            out.print(arena, ",\"offset\":{d}}}", .{f.offset}) catch oom.fail();
        }
        try out.appendSlice(arena, "]}");
    }
    try out.appendSlice(arena, "],\"functions\":[");
    for (functions, 0..) |f, i| {
        if (i > 0) try out.append(arena, ',');
        try out.appendSlice(arena, "{\"name\":");
        try out.appendSlice(arena, jsonString(arena, f.name));
        try out.appendSlice(arena, ",\"library\":");
        try out.appendSlice(arena, jsonString(arena, f.library));
        try out.appendSlice(arena, ",\"importName\":");
        try out.appendSlice(arena, jsonString(arena, f.import_name));
        out.print(arena, ",\"arch\":{d}", .{f.arch}) catch oom.fail();
        try out.appendSlice(arena, ",\"callconv\":");
        try out.appendSlice(arena, jsonString(arena, f.convention));
        try out.appendSlice(arena, ",\"parameterTypes\":[");
        for (f.parameter_types, 0..) |p, pi| {
            if (pi > 0) try out.append(arena, ',');
            try out.appendSlice(arena, jsonString(arena, p));
        }
        try out.appendSlice(arena, "],\"returnType\":");
        try out.appendSlice(arena, jsonString(arena, f.return_type));
        try out.appendSlice(arena, ",\"cParameterTypes\":[");
        for (f.c_parameter_types, 0..) |p, pi| {
            if (pi > 0) try out.append(arena, ',');
            try out.appendSlice(arena, jsonString(arena, p));
        }
        try out.appendSlice(arena, "],\"cReturnType\":");
        try out.appendSlice(arena, jsonString(arena, f.c_return_type));
        try out.appendSlice(arena, "}");
    }
    try out.appendSlice(arena, "]}\n");
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| try std.Io.Dir.cwd().createDirPath(io, path[0..slash]);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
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
        .primitive => |p| std.fmt.allocPrint(arena, "{s}", .{zigtype.primText(p.code)}) catch oom.fail(),
        .typedef, .typeref, .typespec => blk: {
            const n = db.bundle.nameOfType(t);
            break :blk std.fmt.allocPrint(arena, "{s}.{s}", .{ n.ns, n.name }) catch oom.fail();
        },
        .modified => |m| typeSig(db, m.unmodified),
        .pointer => |p| std.fmt.allocPrint(arena, "*{s}", .{typeSig(db, p)}) catch oom.fail(),
        .byref => |p| std.fmt.allocPrint(arena, "*{s}", .{typeSig(db, p)}) catch oom.fail(),
        .szarray => |p| std.fmt.allocPrint(arena, "[*]{s}", .{typeSig(db, p)}) catch oom.fail(),
        .pinned => |p| typeSig(db, p),
        .array => |a| std.fmt.allocPrint(arena, "[{d}]{s}", .{ if (a.sizes.len > 0) a.sizes[0] else 1, typeSig(db, a.element) }) catch oom.fail(),
        .genericInst => |g| blk: {
            var out: std.ArrayList(u8) = .empty;
            out.appendSlice(arena, typeSig(db, g.generic)) catch oom.fail();
            out.append(arena, '<') catch oom.fail();
            for (g.arguments, 0..) |a, i| {
                if (i > 0) out.append(arena, ',') catch oom.fail();
                out.appendSlice(arena, typeSig(db, a)) catch oom.fail();
            }
            out.append(arena, '>') catch oom.fail();
            break :blk out.items;
        },
        .genericTypeParam => |i| std.fmt.allocPrint(arena, "T{d}", .{i}) catch oom.fail(),
        .genericMethodParam => |i| std.fmt.allocPrint(arena, "M{d}", .{i}) catch oom.fail(),
        .functionPointer => |m| methodSigText(db, &m),
        .serializedType => |n| n,
        .systemType => "System.Type",
    };
}

/// Render a type the way the SDK spells it.
///
/// The ABI check compares a generated function's signature with the SDK's
/// own prototype, so the manifest has to state the C spelling rather than
/// the Zig one. The mapping is the SDK's own typedefs: the metadata's
/// `Windows.Win32.Foundation.HANDLE` is `HANDLE`, and the primitive types
/// are the SDK's fixed-width names.
fn cTypeSig(db: *lower.Db, t: *const ir.Type) []const u8 {
    const arena = db.arena;
    return switch (t.*) {
        .primitive => |p| cPrimText(p.code),
        .typedef, .typeref, .typespec => blk: {
            const n = db.bundle.nameOfType(t);
            // The SDK's typedefs are global, so the short name is the C
            // spelling. A name the SDK does not declare as a typedef keeps
            // its namespace, which makes the mismatch visible rather than
            // silently comparing the wrong type.
            break :blk cTypeName(arena, n.ns, n.name);
        },
        .modified => |m| cTypeSig(db, m.unmodified),
        .pointer => |p| std.fmt.allocPrint(arena, "{s}*", .{cTypeSig(db, p)}) catch oom.fail(),
        .byref => |p| std.fmt.allocPrint(arena, "{s}*", .{cTypeSig(db, p)}) catch oom.fail(),
        .szarray => |p| std.fmt.allocPrint(arena, "{s}*", .{cTypeSig(db, p)}) catch oom.fail(),
        .pinned => |p| cTypeSig(db, p),
        .array => |a| std.fmt.allocPrint(arena, "{s}[{d}]", .{ cTypeSig(db, a.element), if (a.sizes.len > 0) a.sizes[0] else 1 }) catch oom.fail(),
        .genericInst => |g| blk: {
            var out: std.ArrayList(u8) = .empty;
            out.appendSlice(arena, cTypeSig(db, g.generic)) catch oom.fail();
            out.append(arena, '<') catch oom.fail();
            for (g.arguments, 0..) |a, i| {
                if (i > 0) out.append(arena, ',') catch oom.fail();
                out.appendSlice(arena, cTypeSig(db, a)) catch oom.fail();
            }
            out.append(arena, '>') catch oom.fail();
            break :blk out.items;
        },
        .genericTypeParam => |i| std.fmt.allocPrint(arena, "T{d}", .{i}) catch oom.fail(),
        .genericMethodParam => |i| std.fmt.allocPrint(arena, "M{d}", .{i}) catch oom.fail(),
        .functionPointer => |m| cMethodSigText(db, &m),
        .serializedType => |n| n,
        .systemType => "System.Type",
    };
}

/// The SDK spelling of a primitive type.
fn cPrimText(code: u8) []const u8 {
    const p = std.enums.fromInt(ir.Prim, code) orelse return "void";
    return switch (p) {
        .void_ => "void",
        .boolean => "BOOL",
        .char => "WCHAR",
        .i1 => "CHAR",
        .u1 => "BYTE",
        .i2 => "SHORT",
        .u2 => "USHORT",
        .i4 => "LONG",
        .u4 => "DWORD",
        .i8 => "LONGLONG",
        .u8 => "ULONGLONG",
        .r4 => "float",
        .r8 => "double",
        .intptr => "INT_PTR",
        .uintptr => "UINT_PTR",
        .string => "LPCWSTR",
        .object, .typedref => "void",
    };
}

/// The C spelling of a named type.
fn cTypeName(arena: std.mem.Allocator, ns: []const u8, name: []const u8) []const u8 {
    // The Foundation namespace holds the SDK's fundamental typedefs, which
    // every other header reuses under the same short name.
    const foundation = "Windows.Win32.Foundation";
    if (std.mem.eql(u8, ns, foundation)) {
        const known = [_][]const u8{
            "BOOL",   "BOOLEAN",  "CHAR",  "PSTR",   "PWSTR",  "HRESULT", "HANDLE",  "HINSTANCE",
            "HWND",   "COLORREF", "DWORD", "LPSTR",  "LPWSTR", "LPCSTR",  "LPCWSTR", "LPVOID",
            "PVOID",  "UINT",     "ULONG", "LONG",   "INT",    "WCHAR",   "WORD",    "BYTE",
            "SIZE_T", "FLOAT",    "INT64", "UINT64", "LPARAM", "WPARAM",  "LRESULT",
        };
        for (known) |k| {
            if (std.mem.eql(u8, name, k)) return name;
        }
    }
    // A GUID is spelled GUID in every SDK header.
    if (std.mem.eql(u8, name, "GUID")) return "GUID";
    // The metadata spells the GUID structure `System.Guid`; the SDK calls it
    // `GUID`.
    if (std.mem.eql(u8, ns, "System") and std.mem.eql(u8, name, "Guid")) return "GUID";
    // Every other record is declared in the SDK under its short name. The
    // namespace only disambiguates the metadata, not the C header, where a
    // name is global.
    if (std.mem.startsWith(u8, ns, "Windows.Win32.")) return name;
    return std.fmt.allocPrint(arena, "{s}.{s}", .{ ns, name }) catch oom.fail();
}

/// The C spelling of a method signature.
fn cMethodSigText(db: *lower.Db, m: *const ir.MethodSig) []const u8 {
    const arena = db.arena;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "fn(") catch oom.fail();
    for (m.parameter_types, 0..) |p, i| {
        if (i > 0) out.append(arena, ',') catch oom.fail();
        out.appendSlice(arena, cTypeSig(db, p)) catch oom.fail();
    }
    out.appendSlice(arena, ")->") catch oom.fail();
    out.appendSlice(arena, cTypeSig(db, m.return_type)) catch oom.fail();
    return out.items;
}

fn methodSigText(db: *const lower.Db, m: *const ir.MethodSig) []const u8 {
    const arena = db.arena;
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "fn(") catch oom.fail();
    for (m.parameter_types, 0..) |p, i| {
        if (i > 0) out.append(arena, ',') catch oom.fail();
        out.appendSlice(arena, typeSig(db, p)) catch oom.fail();
    }
    out.print(arena, ")->{s};callconv={s}/{d};projected={s}", .{
        typeSig(db, m.return_type),         m.calling_convention_name, m.calling_convention,
        overrides.callconvFromMethodSig(m),
    }) catch oom.fail();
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
        out.print(arena, "packed(u{d}){{", .{info.bits}) catch oom.fail();
    } else {
        out.print(arena, "enum({s}){{", .{enumTag(arena, info.bits, info.signed)}) catch oom.fail();
    }
    for (info.members, 0..) |m, i| {
        if (i > 0) out.append(arena, ',') catch oom.fail();
        out.print(arena, "{s}={d}", .{ m.name, m.value }) catch oom.fail();
    }
    out.append(arena, '}') catch oom.fail();
    return out.items;
}

fn declarationSignature(db: *lower.Db, td: u32) []const u8 {
    const arena = db.arena;
    return switch (db.kind[td]) {
        .enum_ => enumSignature(db, td),
        .handle => "handle",
        .typedef_alias => blk: {
            const u = typedefUnderlying(db, td) orelse break :blk "alias(void)";
            break :blk std.fmt.allocPrint(arena, "alias({s})", .{typeSig(db, u)}) catch oom.fail();
        },
        .delegate => blk: {
            var cc: []const u8 = "Winapi/3";
            if (db.attrs.find(@backingInt(ir.Table.TypeDef), td, "UnmanagedFunctionPointer")) |a| {
                if (a.fixed.len > 0) cc = std.fmt.allocPrint(arena, "UnmanagedFunctionPointer/{d}", .{a.fixed[0].asUint()}) catch oom.fail();
            }
            const mr = db.methodsOf(td);
            var mi = mr.start;
            while (mi < mr.limit) : (mi += 1) {
                const m = db.bundle.row(.MethodDef, mi);
                if (std.mem.eql(u8, m.str("name"), "Invoke")) {
                    const sig = m.methodSig("signature");
                    break :blk std.fmt.allocPrint(arena, "{s};delegate-callconv={s};projected={s}", .{
                        methodSigText(db, &sig), cc, delegateCallconv(db, td),
                    }) catch oom.fail();
                }
            }
            break :blk std.fmt.allocPrint(arena, "fn();callconv={s};projected={s}", .{ cc, delegateCallconv(db, td) }) catch oom.fail();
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
                if (is_union) "union" else "struct",                                                  if (explicit) "explicit" else "sequential",
                if (pack) |p| std.fmt.allocPrint(arena, "{d}", .{p}) catch oom.fail() else "default", if (is_union) "true" else "false",
                alignment,                                                                            if (overrides.recordAlignment(db.ns[td], db.short[td]) != null) "audited-sdk" else "metadata",
            }) catch oom.fail();
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = db.bundle.row(.Field, fi);
                if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
                if (db.field_offsets.get(fi)) |off| {
                    out.print(arena, "{s}:{s}@{d},", .{ f.str("name"), typeSig(db, f.typeNode("signature")), off }) catch oom.fail();
                } else {
                    out.print(arena, "{s}:{s},", .{ f.str("name"), typeSig(db, f.typeNode("signature")) }) catch oom.fail();
                }
            }
            for (db.children[td]) |kid| out.print(arena, "nested:{s}:{s},", .{ db.short[kid], declarationSignature(db, kid) }) catch oom.fail();
            out.append(arena, '}') catch oom.fail();
            break :blk out.items;
        },
        .com => blk: {
            var out: std.ArrayList(u8) = .empty;
            out.appendSlice(arena, "com;representation=optional-pointer;callconv=per-method;projected=per-method;vtable{") catch oom.fail();
            if (db.iface_base.get(td)) |bn| out.print(arena, "base:{s}.{s},", .{ bn.ns, bn.name }) catch oom.fail();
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
                }) catch oom.fail();
            }
            out.appendSlice(arena, "}}") catch oom.fail();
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
    out.appendSlice(arena, "variants{") catch oom.fail();
    for (variants, 0..) |v, i| {
        if (i > 0) out.append(arena, '|') catch oom.fail();
        out.print(arena, "arch={s};{s}", .{ v.arch, v.signature }) catch oom.fail();
    }
    out.append(arena, '}') catch oom.fail();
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
                const raw = overrides.implMapCallconv(im.uint("attributes"));
                break :blk std.fmt.allocPrint(db.arena, "{s};import={s}/{s};callconv=ImplMap/{s};projected={s}", .{
                    methodSigText(db, &m.methodSig("signature")),                                                                   im.str("importName"),
                    if (db.bundle.globalHandle(im.handle("importScope"))) |sid| db.bundle.row(.ModuleRef, sid).str("name") else "", @tagName(raw),
                    overrides.callconvFromImplMap(raw),
                }) catch oom.fail();
            },
            .constant => blk: {
                const f = db.rowAt(.Field, row);
                const c = db.rowAt(.Constant, db.const_map.get(md.parentKey(@backingInt(ir.Table.Field), row)).?);
                const v = c.valueNode("value");
                break :blk std.fmt.allocPrint(db.arena, "{s}={d};valueKind={s};width={d};signed={s}", .{
                    typeSig(db, f.typeNode("signature")),           md.constUnsigned(v), @tagName(v.tag), constWidthBits(v, 32),
                    if (constSigned(v, false)) "true" else "false",
                }) catch oom.fail();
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
    return std.fmt.allocPrint(arena, "\"{s}\"", .{jsonStringInner(arena, s)}) catch oom.fail();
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
        db.namespaces.len,                stats.enums,      stats.records,   stats.coms,      stats.delegates,
        stats.handles,                    stats.aliases,    stats.functions, stats.constants, stats.arch_variants,
        stats.skipped_types,              stats.collisions, stats.warnings,  db.attrs.failed, db.failures,
        jsonString(arena, db.diag.items),
    });
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| try std.Io.Dir.cwd().createDirPath(io, path[0..slash]);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

pub const EmitResult = struct {
    stats: Stats,
};

/// Distinguishes concurrent staging directories on the same destination.
///
/// The awake clock is monotonic but not unique across processes, so a
/// process-local counter is mixed in. Two runs that pick the same staging
/// name would both write into the same directory, which is the one failure
/// mode this uniqueness exists to prevent.
var staging_counter = std.atomic.Value(u32).init(0);

fn uniqueSuffix(io: std.Io) u64 {
    const n = staging_counter.fetchAdd(1, .monotonic);
    const stamp = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const stamp_bits: u64 = @bitCast(@as(i64, @intCast(stamp)));
    return stamp_bits ^ (@as(u64, n) *% 0x9E3779B97F4A7C15);
}

/// A staging directory that replaces the destination only after generation
/// fully succeeded.
///
/// The generator writes ~700 files and ~90 MB per run. Writing them straight
/// into the destination means a failure half-way through leaves a tree that
/// mixes the previous generation with the new one: the old namespaces are
/// already deleted, some new ones are missing, and the result looks like a
/// complete library while being neither the old nor the new one.
///
/// Instead the generator renders into a staging directory next to the
/// destination and swaps it in with a single rename once every file is
/// written and every diagnostic is known. A failed run therefore leaves the
/// previous output untouched.
const Staging = struct {
    /// Directory the staged tree is written to.
    path: []const u8,
    /// Directory the staged tree replaces.
    destination: []const u8,
    /// Directory the previous output is moved aside to, if it existed.
    backup: ?[]const u8 = null,
    io: std.Io,
    committed: bool = false,

    /// Remove staging directories left behind by a crashed earlier run.
    ///
    /// A killed generator cannot clean up after itself, so its staging
    /// directory survives. Removing the stale ones keeps repeated failed runs
    /// from filling the output directory with ~90 MB trees each.
    fn cleanStale(arena: std.mem.Allocator, io: std.Io, destination: []const u8) void {
        const parent = std.fs.path.dirname(destination) orelse ".";
        const leaf = std.fs.path.basename(destination);
        if (leaf.len == 0) return;
        const prefix = std.fmt.allocPrint(arena, "{s}.staging-", .{leaf}) catch return;
        var dir = std.Io.Dir.cwd().openDir(io, parent, .{ .iterate = true }) catch return;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            if (!std.mem.startsWith(u8, entry.name, prefix)) continue;
            dir.deleteTree(io, entry.name) catch {};
        }
    }

    fn create(arena: std.mem.Allocator, io: std.Io, destination: []const u8) !Staging {
        // The staging directory must share a parent with the destination so the
        // final rename stays within one volume and is therefore atomic.
        const parent = std.fs.path.dirname(destination) orelse ".";
        const leaf = std.fs.path.basename(destination);
        if (leaf.len == 0) return error.InvalidDestination;
        cleanStale(arena, io, destination);
        const unique = try std.fmt.allocPrint(arena, "{s}.staging-{x}", .{ leaf, uniqueSuffix(io) });
        const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ parent, unique });
        try std.Io.Dir.cwd().createDirPath(io, path);
        return .{ .path = path, .destination = destination, .io = io };
    }

    /// Swap the staged tree in for the destination.
    ///
    /// The previous output is renamed aside first so the swap is a single
    /// directory rename. If that rename fails the previous output is restored,
    /// so the destination is never left missing.
    fn commit(self: *Staging, arena: std.mem.Allocator) !void {
        const cwd = std.Io.Dir.cwd();
        const destination_exists = blk: {
            cwd.access(self.io, self.destination, .{}) catch |err| switch (err) {
                error.FileNotFound => break :blk false,
                else => return err,
            };
            break :blk true;
        };

        if (destination_exists) {
            const parent = std.fs.path.dirname(self.destination) orelse ".";
            const leaf = std.fs.path.basename(self.destination);
            const backup = try std.fmt.allocPrint(arena, "{s}/{s}.backup-{x}", .{
                parent,
                leaf,
                uniqueSuffix(self.io),
            });
            try cwd.rename(self.destination, cwd, backup, self.io);
            self.backup = backup;
        }

        cwd.rename(self.path, cwd, self.destination, self.io) catch |err| {
            // The swap failed. Put the previous output back so the destination
            // is never missing because of a failed generation.
            if (self.backup) |backup| {
                cwd.rename(backup, cwd, self.destination, self.io) catch {};
            }
            return err;
        };
        self.committed = true;

        if (self.backup) |backup| {
            cwd.deleteTree(self.io, backup) catch {};
        }
    }

    /// Remove the staged tree. A no-op once the tree was committed.
    fn discard(self: *Staging) void {
        if (self.committed) return;
        std.Io.Dir.cwd().deleteTree(self.io, self.path) catch {};
    }
};

pub fn generate(arena: std.mem.Allocator, io: std.Io, db: *lower.Db, opts: Options) !Stats {
    var stats: Stats = .{};
    for (0..db.bundle.count(.TypeDef)) |i| {
        if (db.parent[i] == null and db.kind[i] == .skip) stats.skipped_types += 1;
    }
    // Packing annotations must be valid on every supported target. Use the
    // smallest pointer width while deciding whether an explicit align is needed;
    // omitting it when safe preserves each target's natural (larger) alignment.
    const saved_pointer_bytes = db.pointer_bytes;
    defer db.pointer_bytes = saved_pointer_bytes;
    db.pointer_bytes = 4;

    // Render into a staging directory. Nothing in the destination is touched
    // until the whole tree has been written and every diagnostic is known.
    var staging = try Staging.create(arena, io, opts.out_dir);
    defer staging.discard();

    var staged_opts = opts;
    staged_opts.out_dir = staging.path;
    // The destination's `src/win32` tree is replaced wholesale by the staged
    // one, so the stale tree does not need to be deleted up front.
    {
        const src_dir = try std.fmt.allocPrint(arena, "{s}/src", .{staging.path});
        const win32_dir = try std.fmt.allocPrint(arena, "{s}/win32", .{src_dir});
        std.Io.Dir.cwd().deleteTree(io, win32_dir) catch {};
    }

    for (db.namespaces) |*nsi| {
        try emitNamespace(arena, io, db, nsi, staged_opts, &stats);
        try emitLayoutAssertions(arena, io, db, nsi, staged_opts);
    }
    try emitRoot(arena, io, db, staged_opts);

    // Pure Zig library tree only: no build files, docs, license, or in-tree reports.
    const runtime = try std.Io.Dir.cwd().readFileAlloc(io, opts.runtime_file, arena, .unlimited);
    try writeOut(arena, io, staging.path, "src/zig.zig", runtime);
    // The macro helpers are hand-written, like the runtime, and are copied
    // next to it so a consumer can reach them through the same import.
    const macros = try std.Io.Dir.cwd().readFileAlloc(io, opts.macros_file, arena, .unlimited);
    try writeOut(arena, io, staging.path, "src/macros.zig", macros);

    // The reports describe the generated tree, so they are written only after
    // the tree is complete. They live outside the library tree and are
    // replaced in place.
    if (opts.api_report) |path| try writeApiReport(arena, io, path, db);
    if (opts.generation_report) |path| try writeGenerationReport(arena, io, path, db, stats);
    if (opts.abi_manifest) |path| try writeAbiManifest(arena, io, path, db);

    // A failed run must not replace a good tree with a partial one.
    if (db.failures != 0) return error.UnresolvedNamedType;

    try staging.commit(arena);
    return stats;
}
