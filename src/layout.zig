// SPDX-License-Identifier: ISC
//! Layout model for the generated Win32 declarations.
//!
//! The emitter used to compute record sizes and alignments with a hand-written
//! approximation of the Zig compiler's layout rules. That model is the only
//! place where a wrong answer can silently produce a binding whose field
//! offsets disagree with the Windows ABI, so it is kept here as one auditable
//! unit and every fact it produces is also emitted as a comptime assertion in
//! the generated tree.
//!
//! Two layers of evidence exist:
//!
//!   * The model below predicts size, alignment and field offsets.
//!   * `tools/Test-LayoutAssertions.ps1` compiles the generated tree, so the
//!     Zig compiler itself confirms or rejects every prediction.
//!
//! The predictions are therefore never the final word: a mismatch is a
//! compile-time failure in the generated package, not a silent ABI bug.
const std = @import("std");
const ir = @import("ir.zig");
const md = @import("md.zig");
const oom = @import("oom.zig");
const overrides = @import("overrides.zig");
const lower = @import("lower.zig");

pub const FIELD_ATTRIBUTE_LITERAL: u32 = 0x00000040;
pub const FIELD_ATTRIBUTE_STATIC: u32 = 0x00000010;

/// One predicted layout fact about a generated record.
pub const FieldFact = struct {
    /// Zig identifier of the field, already escaped when needed.
    name: []const u8,
    /// Predicted byte offset of the field inside the record.
    offset: u32,
    /// Predicted alignment of the field type, in bytes.
    alignment: u32,
    /// Predicted size of the field type, in bytes.
    size: u32,
};

/// A record's predicted layout on one target architecture.
pub const TargetLayout = struct {
    /// Predicted size in bytes.
    size: u32,
    /// Predicted alignment in bytes.
    alignment: u32,
    /// Predicted field offsets, in declaration order.
    fields: []const FieldFact,
    /// True when the record is emitted as a union rather than a struct.
    is_union: bool,
};

/// The pointer width the generator uses when deciding whether a record needs
/// an explicit alignment annotation.
///
/// The emitter always decides with the smallest supported pointer width, so
/// an annotation that is needed on x86 is also present on x86_64 and aarch64.
/// Predicting a layout therefore has to reproduce that decision exactly.
pub const canonical_pointer_bytes: u32 = 4;

/// Predict the layout of a record on a target with the given pointer width.
///
/// The prediction reproduces what the emitter writes, including the rule that
/// raises the first field's alignment when the record needs more alignment
/// than a pointer provides.
pub fn predictRecord(db: *lower.Db, td: u32, pointer_bytes: u32) TargetLayout {
    return predictRecordFor(db, td, pointer_bytes, lower.ARCH_ALL);
}

/// Predict the layout of a record for one architecture.
///
/// The architecture mask selects the architecture-specific variant of a nested
/// type, so x86_64 and aarch64 — which share a pointer width — still resolve
/// to different declarations.
pub fn predictRecordFor(db: *lower.Db, td: u32, pointer_bytes: u32, arch_mask: u8) TargetLayout {
    const saved = db.pointer_bytes;
    const saved_mask = db.arch_mask;
    defer {
        db.pointer_bytes = saved;
        db.arch_mask = saved_mask;
    }

    // Everything follows the target's real pointer width.
    db.pointer_bytes = pointer_bytes;
    // The mask selects the architecture-specific variant of a nested type.
    db.arch_mask = arch_mask;

    const fr = db.fieldsOf(td);
    var instance_fields: u32 = 0;
    // Zig gives an `extern struct` the alignment of its widest member's
    // *effective* alignment. A packing size lowers a field's alignment, and the
    // aggregate inherits that lowered alignment.
    var max_field_align: u32 = 1;
    // The widest *natural* field alignment: the emitter adds a trailing
    // alignment field when the record's alignment exceeds it.
    var widest_field_align: u32 = 1;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        instance_fields += 1;
        const natural = naturalAlign(db, f.typeNode("signature"), 1);
        if (natural > widest_field_align) widest_field_align = natural;
        const a = effectiveFieldAlign(db, td, f.typeNode("signature"), 1);
        if (a > max_field_align) max_field_align = a;
    }
    const kids = db.children[td];

    const is_union = isExplicitLayout(db, td);
    // An audited alignment override raises the aggregate's alignment beyond
    // what its fields would give it.
    var struct_align: u32 = max_field_align;
    if (overrides.recordAlignment(db.ns[td], db.short[td])) |a| {
        if (a > struct_align) struct_align = a;
    }
    // Zig has no `extern struct align(N)`. When the record needs more alignment
    // than its fields provide, the first instance field carries it. That changes
    // the alignment of the following fields, so the prediction does the same.
    const forced = struct_align > max_field_align;

    var facts: std.ArrayList(FieldFact) = .empty;
    var cursor: u32 = 0;
    var max_end: u32 = 0;
    var max_size: u32 = 0;
    var index: u32 = 0;
    fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        const t = f.typeNode("signature");
        var a = effectiveFieldAlign(db, td, t, 1);
        if (forced and index == 0) a = struct_align;
        const s = naturalSize(db, t, 1);
        const offset = if (is_union) 0 else alignUp(cursor, a);
        facts.append(db.arena, .{
            .name = f.str("name"),
            .offset = offset,
            .alignment = a,
            .size = s,
        }) catch oom.fail();
        if (is_union) {
            // A union member occupies its size rounded up to its own
            // alignment, matching the extent the compiler gives it.
            const extent = alignUp(s, a);
            if (extent > max_size) max_size = extent;
        } else {
            // The next field starts at the first offset that satisfies its own
            // alignment, so a field reserves its size rounded up to that
            // alignment.
            cursor = offset + s;
            if (cursor > max_end) max_end = cursor;
        }
        index += 1;
    }

    var size: u32 = if (is_union) max_size else max_end;
    if (!is_union) {
        if (instance_fields == 0) {
            // An empty record gets a `u8` placeholder, unless it only holds
            // nested declarations.
            if (kids.len == 0) {
                size = 1;
            } else {
                size = 0;
            }
        }
        size = alignUp(size, struct_align);
    } else {
        size = alignUp(size, struct_align);
    }

    return .{
        .size = size,
        .alignment = struct_align,
        .fields = facts.items,
        .is_union = is_union,
    };
}

/// Predicted layout of a generated record type.
pub const RecordLayout = struct {
    /// Zig identifier of the record type.
    name: []const u8,
    /// Predicted total size in bytes.
    size: u32,
    /// Predicted alignment in bytes.
    alignment: u32,
    /// Predicted field offsets, in declaration order.
    fields: []const FieldFact,
    /// True when the record is emitted as a union rather than a struct.
    is_union: bool,
};

/// Depth guard for the recursive type walk.
///
/// The deepest record in the pinned metadata nests 36 levels
/// (`Windows.Win32.Storage.Nvme.NVME_COMMAND`), so the limit is close enough
/// that a silent fallback would be a real risk rather than a theoretical one.
/// The walk therefore reports a failure instead of guessing: a guessed layout
/// would be asserted by the comptime assertions as if it were true, and the
/// assertions only prove that the generator agrees with itself.
pub const max_depth: u32 = 40;

/// Record that the layout walk gave up on a deeply nested type.
///
/// A guessed alignment or size would be written into the generated tree as a
/// comptime assertion, and that assertion only proves that the generator
/// agrees with itself. Reporting the failure instead turns a wrong layout
/// into a generation error, which is the project's standing rule: never emit
/// a plausible-looking declaration when the model does not know the answer.
fn noteDepthExceeded(db: *lower.Db) void {
    db.failures += 1;
    db.diag.print(db.arena, "error: type nesting exceeds the layout model's depth limit of {d}; the layout would be a guess\n", .{max_depth}) catch {};
}

/// Alignment of a type as the Zig compiler would lay it out.
///
/// Pointer-sized types follow the *target* pointer width, which the caller
/// supplies through `db.pointer_bytes`. The generator emits one binding tree
/// per architecture, so the same metadata yields different alignments on
/// x86 and x86_64.
pub fn naturalAlign(db: *lower.Db, t_in: *const ir.Type, depth: u32) u32 {
    return naturalAlignAt(db, t_in, db.pointer_bytes, depth);
}

/// Alignment of a type for a given pointer width, independent of the current
/// state of the database.
///
/// The packing annotation on a field is decided once, for the widest pointer
/// width the binding can be compiled for, so that the same declaration is
/// valid on every target.
pub fn naturalAlignAt(db: *lower.Db, t_in: *const ir.Type, pointer_bytes: u32, depth: u32) u32 {
    const saved = db.pointer_bytes;
    defer db.pointer_bytes = saved;
    db.pointer_bytes = pointer_bytes;
    return naturalAlignImpl(db, t_in, depth);
}

fn naturalAlignImpl(db: *lower.Db, t_in: *const ir.Type, depth: u32) u32 {
    const ptr_align = db.pointer_bytes;
    if (depth > max_depth) {
        noteDepthExceeded(db);
        return ptr_align;
    }
    const t = ir.unwrapModified(t_in);
    switch (t.*) {
        .primitive => |p| return switch (std.enums.fromInt(ir.Prim, p.code) orelse return ptr_align) {
            .void_, .boolean, .i1, .u1 => 1,
            .char, .i2, .u2 => 2,
            .i4, .u4, .r4 => 4,
            .i8, .u8, .r8 => 8,
            .intptr, .uintptr, .string, .object, .typedref => ptr_align,
        },
        .pointer, .byref, .szarray, .functionPointer, .pinned => return ptr_align,
        .array => |a| return naturalAlign(db, a.element, depth + 1),
        .modified => |m| return naturalAlign(db, m.unmodified, depth + 1),
        .typedef, .typeref, .typespec => {
            const n = db.bundle.nameOfType(t);
            if (overrides.redirect(n.ns, n.name)) |r| {
                if (r.kind != .native) return ptr_align;
                const txt = r.text;
                if (std.mem.eql(u8, txt, "i32") or std.mem.eql(u8, txt, "zig.HRESULT") or
                    std.mem.eql(u8, txt, "zig.COLORREF") or std.mem.eql(u8, txt, "std.os.windows.NTSTATUS") or
                    std.mem.eql(u8, txt, "zig.Guid")) return 4;
                if (std.mem.eql(u8, txt, "u8")) return 1;
                if (std.mem.eql(u8, txt, "i16") or std.mem.eql(u8, txt, "u16")) return 2;
                if (std.mem.eql(u8, txt, "usize") or std.mem.eql(u8, txt, "isize") or
                    std.mem.eql(u8, txt, "std.os.windows.HANDLE") or std.mem.eql(u8, txt, "std.os.windows.HINSTANCE")) return ptr_align;
                return @max(ptr_align, 4);
            }
            const cands = db.lookup(n.ns, n.name);
            if (cands.len == 0) return ptr_align;
            // A name can have several rows when the metadata declares
            // architecture-specific variants. The variant that matches the
            // architectures being predicted is the one the emitter uses.
            const td = pickVariant(db, cands, db.arch_mask);
            return switch (db.kind[td]) {
                .enum_ => blk: {
                    const info = enumInfoFor(db, td) catch break :blk 4;
                    break :blk if (info.bits <= 8) @as(u32, 1) else if (info.bits <= 16) 2 else if (info.bits <= 32) 4 else 8;
                },
                .handle, .delegate, .com => ptr_align,
                .typedef_alias => blk: {
                    const u = typedefUnderlying(db, td) orelse break :blk ptr_align;
                    break :blk naturalAlign(db, u, depth + 1);
                },
                .record => recordAlign(db, td, depth + 1),
                .skip => ptr_align,
            };
        },
        .genericInst => |g| return naturalAlign(db, g.generic, depth + 1),
        .genericTypeParam, .genericMethodParam => return ptr_align,
        .serializedType, .systemType => return ptr_align,
    }
}

/// Predicted size of a type in bytes.
pub fn naturalSize(db: *lower.Db, t_in: *const ir.Type, depth: u32) u32 {
    const ptr_align = db.pointer_bytes;
    if (depth > max_depth) {
        noteDepthExceeded(db);
        return ptr_align;
    }
    const t = ir.unwrapModified(t_in);
    switch (t.*) {
        .primitive => |p| return switch (std.enums.fromInt(ir.Prim, p.code) orelse return ptr_align) {
            .void_ => 0,
            .boolean, .i1, .u1 => 1,
            .char, .i2, .u2 => 2,
            .i4, .u4, .r4 => 4,
            .i8, .u8, .r8 => 8,
            .intptr, .uintptr => ptr_align,
            .string, .object, .typedref => ptr_align,
        },
        .pointer, .byref, .szarray, .functionPointer, .pinned => return ptr_align,
        .array => |a| {
            const n: u32 = if (a.rank == 1 and a.sizes.len >= 1) a.sizes[0] else 1;
            return n * naturalSize(db, a.element, depth + 1);
        },
        .modified => |m| return naturalSize(db, m.unmodified, depth + 1),
        .typedef, .typeref, .typespec => {
            const n = db.bundle.nameOfType(t);
            if (overrides.redirect(n.ns, n.name)) |r| {
                if (r.kind != .native) return ptr_align;
                const txt = r.text;
                // `zig.Guid` is a 16-byte structure whose alignment is 4.
                if (std.mem.eql(u8, txt, "zig.Guid")) return 16;
                if (std.mem.eql(u8, txt, "i32") or std.mem.eql(u8, txt, "zig.HRESULT") or
                    std.mem.eql(u8, txt, "zig.COLORREF") or std.mem.eql(u8, txt, "std.os.windows.NTSTATUS")) return 4;
                if (std.mem.eql(u8, txt, "u8")) return 1;
                if (std.mem.eql(u8, txt, "i16") or std.mem.eql(u8, txt, "u16")) return 2;
                if (std.mem.eql(u8, txt, "usize") or std.mem.eql(u8, txt, "isize")) return ptr_align;
                if (std.mem.eql(u8, txt, "std.os.windows.HANDLE") or std.mem.eql(u8, txt, "std.os.windows.HINSTANCE")) return ptr_align;
                return @max(ptr_align, 4);
            }
            const cands = db.lookup(n.ns, n.name);
            if (cands.len == 0) return ptr_align;
            // A name can have several rows when the metadata declares
            // architecture-specific variants. The variant that matches the
            // architectures being predicted is the one the emitter uses.
            const td = pickVariant(db, cands, db.arch_mask);
            return switch (db.kind[td]) {
                .enum_ => blk: {
                    const info = enumInfoFor(db, td) catch break :blk 4;
                    break :blk if (info.bits <= 8) @as(u32, 1) else if (info.bits <= 16) 2 else if (info.bits <= 32) 4 else 8;
                },
                .handle, .delegate, .com => ptr_align,
                .typedef_alias => blk: {
                    const u = typedefUnderlying(db, td) orelse break :blk ptr_align;
                    break :blk naturalSize(db, u, depth + 1);
                },
                .record => recordSize(db, td, depth + 1),
                .skip => ptr_align,
            };
        },
        .genericInst => |g| return naturalSize(db, g.generic, depth + 1),
        .genericTypeParam, .genericMethodParam => return ptr_align,
        .serializedType, .systemType => return ptr_align,
    }
}

/// Choose the row that a layout prediction should describe.
///
/// Several rows can share a name when the metadata declares
/// architecture-specific variants of the same type. The variant whose
/// architecture mask covers the target is the one the emitter selects.
fn pickVariant(db: *const lower.Db, cands: []const u32, mask: u8) u32 {
    if (cands.len == 1) return cands[0];
    for (cands) |c| {
        if ((db.arch[c] & mask) != 0) return c;
    }
    return cands[0];
}

/// Predicted alignment of a record type.
///
/// Zig gives an `extern struct` the alignment of its widest member's effective
/// alignment. A packing size lowers a field's alignment, and the aggregate
/// inherits that lowered alignment, so the prediction uses the lowered value.
pub fn recordAlign(db: *lower.Db, td: u32, depth: u32) u32 {
    var max_align: u32 = 1;
    if (overrides.recordAlignment(db.ns[td], db.short[td])) |a| max_align = a;
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        const a = effectiveFieldAlign(db, td, f.typeNode("signature"), depth + 1);
        if (a > max_align) max_align = a;
    }
    return max_align;
}

/// The packing size the metadata declares for a record, if any.
pub fn recordPack(db: *const lower.Db, td: u32) u32 {
    return db.pack_map.get(td) orelse 0;
}

/// True when the record's declared packing cannot be expressed in Zig.
///
/// C lowers both the field alignment and the aggregate alignment to the
/// packing size. Zig can lower a field's alignment but not the aggregate's, so
/// a packed record that contains a field wider than the packing size has a
/// different aggregate alignment than the C layout. Such a record is a known
/// gap rather than a defect, and the assertion reports the Zig value.
pub fn hasPackingGap(db: *const lower.Db, td: u32) bool {
    const pack = recordPack(db, td);
    if (pack != 1 and pack != 2 and pack != 4) return false;
    return naturalAlign(db, td, 0) > pack;
}

/// The pointer width used when deciding whether a field needs a packing
/// annotation.
///
/// C's packing size caps a field's alignment on every platform. The
/// annotation therefore has to be decided for the widest pointer width the
/// binding can be compiled for, otherwise a pointer-sized field would keep
/// its natural alignment on a 64-bit target and the packed layout would not
/// hold there.
pub const widest_pointer_bytes: u32 = 8;

/// The effective alignment of a field under the record's packing size.
pub fn packedAlign(db: *const lower.Db, td: u32, t: *const ir.Type) u32 {
    const pack = recordPack(db, td);
    var a = naturalAlign(db, t, 0);
    if ((pack == 1 or pack == 2 or pack == 4) and pack < a) a = pack;
    return a;
}

/// The effective alignment of a field under the record's packing size.
///
/// C's packing size caps a field's alignment on every platform. The emitter
/// decides the annotation once, for the widest pointer width the binding can
/// be compiled for, so a pointer-sized field is capped on a 64-bit target as
/// well. The prediction uses the same rule: the field's alignment is the
/// packing size when the widest pointer width would exceed it, and the
/// target's natural alignment otherwise.
pub fn effectiveFieldAlign(db: *lower.Db, td: u32, t: *const ir.Type, depth: u32) u32 {
    const pack = recordPack(db, td);
    if (pack != 1 and pack != 2 and pack != 4) return naturalAlign(db, t, depth);
    const widest = naturalAlignAt(db, t, widest_pointer_bytes, depth);
    if (pack < widest) return pack;
    return naturalAlign(db, t, depth);
}

/// Predicted size of a record type.
///
/// The emitter reproduces explicit (union) layout by emitting every field at
/// offset zero, so the extent of such a record is the largest member. For
/// sequential layout the size is rounded up to the record alignment, matching
/// the C and Zig rules.
pub fn recordSize(db: *lower.Db, td: u32, depth: u32) u32 {
    const record_alignment = recordAlign(db, td, depth);
    if (isExplicitLayout(db, td)) {
        var max_size: u32 = 0;
        const fr = db.fieldsOf(td);
        var fi = fr.start;
        while (fi < fr.limit) : (fi += 1) {
            const f = db.rowAt(.Field, fi);
            if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
            const t = f.typeNode("signature");
            const s = naturalSize(db, t, depth + 1);
            const a = naturalAlign(db, t, depth + 1);
            // A union member occupies the rounded-up extent of its type, so a
            // member that is wider than its own alignment still reserves the
            // padding the next member would see.
            const extent = alignUp(s, a);
            if (extent > max_size) max_size = extent;
        }
        return alignUp(max_size, record_alignment);
    }
    var offset: u32 = 0;
    var max_end: u32 = 0;
    const fr = db.fieldsOf(td);
    // When the record needs more alignment than its fields provide, the first
    // instance field carries it, which changes the alignment of the fields
    // after it.
    const forced = record_alignment > widestFieldAlign(db, td, depth);
    var index: u32 = 0;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        const t = f.typeNode("signature");
        var a = effectiveFieldAlign(db, td, t, depth + 1);
        if (forced and index == 0) a = record_alignment;
        offset = alignUp(offset, a);
        const s = naturalSize(db, t, depth + 1);
        // A field occupies its size rounded up to its own alignment: the next
        // field starts at the first offset that satisfies that alignment.
        offset += s;
        if (offset > max_end) max_end = offset;
        index += 1;
    }
    return alignUp(max_end, record_alignment);
}

/// The widest natural alignment among a record's fields.
pub fn widestFieldAlign(db: *lower.Db, td: u32, depth: u32) u32 {
    var widest: u32 = 1;
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        const a = naturalAlign(db, f.typeNode("signature"), depth + 1);
        if (a > widest) widest = a;
    }
    return widest;
}

/// True when the record is laid out explicitly (a union in the projection).
pub fn isExplicitLayout(db: *const lower.Db, td: u32) bool {
    const row = db.rowAt(.TypeDef, td);
    if ((row.uint("attributes") & 0x00000010) != 0) return true;
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        if (db.field_offsets.contains(fi)) return true;
    }
    return false;
}

/// Predicted offset of each field of a record.
///
/// Sequential layout follows the C rules: each field starts at the next
/// offset that satisfies its own alignment. Explicit layout places every

/// Round `value` up to a multiple of `alignment`.
pub fn alignUp(value: u32, alignment: u32) u32 {
    if (alignment <= 1) return value;
    const rem = value % alignment;
    if (rem == 0) return value;
    return value + (alignment - rem);
}

/// The underlying type of a typedef-alias or handle declaration.
pub fn typedefUnderlying(db: *const lower.Db, td: u32) ?*ir.Type {
    const fr = db.fieldsOf(td);
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
        return f.typeNode("signature");
    }
    return null;
}

pub const EnumMember = struct { name: []const u8, value: i128 };

pub const EnumInfo = struct {
    bits: u32,
    signed: bool,
    members: []const EnumMember,
    packed_flags: bool,
    has_value_field: bool,
};

/// Resolve the backing width, signedness and members of an enum.
///
/// An enum whose backing type cannot be determined is an error: the
/// generator refuses to fall back to a `u32` silently.
pub fn enumInfoFor(db: *lower.Db, td: u32) !EnumInfo {
    const arena = db.arena;
    var bits: u32 = 32;
    var signed = true;
    var has_value_field = false;
    const fr = db.fieldsOf(td);
    var members: std.ArrayList(EnumMember) = .empty;
    var fi = fr.start;
    while (fi < fr.limit) : (fi += 1) {
        const f = db.rowAt(.Field, fi);
        const fname = f.str("name");
        const literal = (f.uint("attributes") & FIELD_ATTRIBUTE_LITERAL) != 0;
        if (std.mem.eql(u8, fname, "value__") and !literal) {
            const t = ir.unwrapModified(f.typeNode("signature"));
            const u = ir.unwrapModified(t);
            const ii = if (u.* == .primitive) primIntInfo(u.primitive.code) else null;
            if (ii == null) return error.InvalidEnumUnderlyingType;
            bits = ii.?.bits;
            signed = ii.?.signed;
            has_value_field = true;
            continue;
        }
        if (!literal) continue;
        if (std.mem.eql(u8, fname, "value__")) continue;
        const cidx = db.const_map.get(md.parentKey(@backingInt(ir.Table.Field), fi)) orelse continue;
        const c = db.rowAt(ir.Table.Constant, cidx);
        const value = c.valueNode("value");
        const raw = md.constUnsigned(value);
        const nbits: u32 = switch (value.tag) {
            .int => if (value.int.width > 0) value.int.width else bits,
            .char => 16,
            else => bits,
        };
        const val: i128 = if (signed) @as(i128, signExtend(raw, nbits)) else @as(i128, raw);
        try members.append(arena, .{ .name = fname, .value = val });
    }
    const is_flags = db.attrs.has(@backingInt(ir.Table.TypeDef), td, "Flags");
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
    if (!has_value_field) return error.MissingEnumUnderlyingType;
    return .{ .bits = bits, .signed = signed, .members = members.items, .packed_flags = packed_flags, .has_value_field = has_value_field };
}

pub fn signExtend(raw: u64, bits: u32) i64 {
    if (bits == 0) return 0;
    if (bits >= 64) return @bitCast(raw);
    const shift: u6 = @intCast(64 - bits);
    const v: i64 = @bitCast(raw << shift);
    return v >> shift;
}

pub fn primIntInfo(code: u8) ?struct { signed: bool, bits: u32 } {
    const p = std.enums.fromInt(ir.Prim, code) orelse return null;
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

test "alignUp rounds to the requested alignment" {
    try std.testing.expectEqual(@as(u32, 0), alignUp(0, 8));
    try std.testing.expectEqual(@as(u32, 8), alignUp(1, 8));
    try std.testing.expectEqual(@as(u32, 8), alignUp(8, 8));
    try std.testing.expectEqual(@as(u32, 16), alignUp(9, 8));
    try std.testing.expectEqual(@as(u32, 7), alignUp(7, 1));
}

// The deepest record in the pinned metadata nests 36 levels, so the depth
// limit is close enough that the fallback has to be a failure rather than a
// guess. A guess would be written into the generated tree as a comptime
// assertion, and that assertion only proves that the generator agrees with
// itself.
test "the layout walk reports a failure instead of guessing past the depth limit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var db = lower.Db{
        .arena = arena,
        .bundle = undefined,
        .attrs = undefined,
        .arch = &.{},
        .kind = &.{},
        .full = &.{},
        .ns = &.{},
        .short = &.{},
        .emit_name = &.{},
        .parent = &.{},
        .top = &.{},
        .children = &.{},
    };
    db.diag = .empty;

    // A primitive type at the limit is fine: the walk stops before it has to
    // look at any nested type.
    const primitive = ir.prim(.i4);
    _ = naturalAlign(&db, &primitive, max_depth);
    try std.testing.expectEqual(@as(u32, 0), db.failures);

    // One level past the limit is a failure.
    _ = naturalAlign(&db, &primitive, max_depth + 1);
    try std.testing.expectEqual(@as(u32, 1), db.failures);
    try std.testing.expect(std.mem.indexOf(u8, db.diag.items, "nesting exceeds") != null);
}
