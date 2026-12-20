// SPDX-License-Identifier: ISC
const std = @import("std");
const oom = @import("oom.zig");
const ir = @import("ir.zig");
const md = @import("md.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");

pub const ARCH_X86: u8 = 1;
pub const ARCH_X64: u8 = 2;
pub const ARCH_ARM64: u8 = 4;
pub const ARCH_ALL: u8 = 7;

const TYPE_ATTRIBUTE_INTERFACE: u32 = 0x00000020;
const FIELD_ATTRIBUTE_LITERAL: u32 = 0x00000040;
const FIELD_ATTRIBUTE_STATIC: u32 = 0x00000010;
const METHOD_ATTRIBUTE_PINVOKE_IMPL: u32 = 0x00002000;

pub const Kind = enum {
    skip,
    enum_,
    record,
    com,
    delegate,
    handle,
    typedef_alias,
};

pub const NsInfo = struct {
    full: []const u8,
    path: naming.NamespacePath,
    children: std.ArrayListUnmanaged(u32) = .empty,
    decl_types: std.ArrayListUnmanaged(u32) = .empty,
    has_functions: bool = false,
    has_constants: bool = false,
    apis_td: ?u32 = null,
};

pub const RowRange = struct { start: u32 = 0, limit: u32 = 0 };

pub const Db = struct {
    arena: std.mem.Allocator,
    bundle: *const ir.Bundle,
    attrs: ir.AttrMap,
    /// Pointer width of the bindings' target, not of the generator host.
    /// The emitter supplies this for every supported architecture variant.
    pointer_bytes: u32 = @sizeOf(usize),
    /// Architectures the current layout prediction covers. A type name can map
    /// to several rows when the metadata declares architecture-specific
    /// variants; the prediction uses the mask to pick the matching one.
    arch_mask: u8 = ARCH_ALL,
    arch: []u8,
    kind: []Kind,
    full: [][]const u8,
    ns: [][]const u8,
    short: [][]const u8,
    emit_name: [][]const u8,
    parent: []?u32,
    top: []u32,
    children: [][]u32,
    key_map: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{},
    namespaces: []NsInfo = &.{},
    ns_map: std.StringHashMapUnmanaged(u32) = .{},
    arch_enum: std.AutoHashMapUnmanaged(u64, u8) = .{},
    method_arch: std.AutoHashMapUnmanaged(u32, u8) = .{},
    const_map: std.AutoHashMapUnmanaged(u64, u32) = .{},
    impl_map: std.AutoHashMapUnmanaged(u32, u32) = .{},
    iface_base: std.AutoHashMapUnmanaged(u32, md.Name) = .{},
    iface_impls: std.AutoHashMapUnmanaged(u32, std.ArrayListUnmanaged(md.Name)) = .{},
    pack_map: std.AutoHashMapUnmanaged(u32, u32) = .{},
    field_offsets: std.AutoHashMapUnmanaged(u32, u32) = .{},
    diag: std.ArrayList(u8) = .empty,
    failures: u32 = 0,

    pub fn rowAt(self: *const Db, table: ir.Table, gid: u32) *const ir.Record {
        return self.bundle.row(table, gid);
    }

    fn sourceAssembly(self: *const Db, table: ir.Table, gid: u32) u32 {
        return self.bundle.row(table, gid).assembly;
    }

    /// Global row range of a TypeDef's fields.
    pub fn fieldsOf(self: *const Db, td: u32) RowRange {
        const rec = self.bundle.row(.TypeDef, td);
        const range = rec.range("fieldRange");
        const start = if (range.count == 0) 0 else self.bundle.fieldRangeGlobal(rec.assembly, range.start);
        return .{ .start = start, .limit = start + range.count };
    }

    /// Global row range of a TypeDef's methods.
    pub fn methodsOf(self: *const Db, td: u32) RowRange {
        const rec = self.bundle.row(.TypeDef, td);
        const range = rec.range("methodRange");
        const start = if (range.count == 0) 0 else self.bundle.methodRangeGlobal(rec.assembly, range.start);
        return .{ .start = start, .limit = start + range.count };
    }

    /// Global row range of a MethodDef's Param rows.
    pub fn paramsOf(self: *const Db, mi: u32) RowRange {
        const rec = self.bundle.row(.MethodDef, mi);
        const range = rec.range("paramRange");
        const start = if (range.count == 0) 0 else self.bundle.paramRangeGlobal(rec.assembly, range.start);
        return .{ .start = start, .limit = start + range.count };
    }

    pub fn build(arena: std.mem.Allocator, bundle: *const ir.Bundle, attrs: ir.AttrMap) !Db {
        const n = bundle.count(.TypeDef);
        var db: Db = .{
            .arena = arena,
            .bundle = bundle,
            .attrs = attrs,
            .arch = try arena.alloc(u8, n),
            .kind = try arena.alloc(Kind, n),
            .full = try arena.alloc([]const u8, n),
            .ns = try arena.alloc([]const u8, n),
            .short = try arena.alloc([]const u8, n),
            .emit_name = try arena.alloc([]const u8, n),
            .parent = try arena.alloc(?u32, n),
            .top = try arena.alloc(u32, n),
            .children = try arena.alloc([]u32, n),
        };
        @memset(db.arch, 0);
        @memset(db.kind, .skip);
        @memset(db.full, "");
        @memset(db.ns, "");
        @memset(db.short, "");
        @memset(db.emit_name, "");
        @memset(db.parent, null);
        @memset(db.top, 0);
        @memset(db.children, &.{});

        var child_lists = try arena.alloc(std.ArrayListUnmanaged(u32), n);
        for (child_lists) |*c| c.* = .empty;
        for (bundle.records) |*nc| {
            if (nc.kind != .NestedClass) continue;
            const nested_h = nc.handle("nested");
            const enclosing_h = nc.handle("enclosing");
            const g_nested = bundle.globalHandle(nested_h) orelse continue;
            const g_enclosing = bundle.globalHandle(enclosing_h) orelse continue;
            if (g_nested >= n or g_enclosing >= n) continue;
            db.parent[g_nested] = g_enclosing;
            try child_lists[g_enclosing].append(arena, g_nested);
        }
        for (child_lists, 0..) |c, i| db.children[i] = c.items;

        // Constant lookup: (parent table, global parent row) -> global Constant row.
        for (bundle.records) |*c| {
            if (c.kind != .Constant) continue;
            const parent = c.handle("parent");
            const pglobal = bundle.globalHandle(parent) orelse continue;
            const gid = bundle.global(@backingInt(ir.Table.Constant), c.assembly, c.rid);
            try db.const_map.put(arena, md.parentKey(parent.table, pglobal), gid);
        }

        // Preserve every InterfaceImpl row. A single inheritance edge can be
        // projected; multiple edges need an explicit inheritance policy.
        for (bundle.records) |*ii| {
            if (ii.kind != .InterfaceImpl) continue;
            const cls = bundle.globalHandle(ii.handle("parentType")) orelse continue;
            const iname = bundle.nameOfHandle(ii.handle("interface"));
            if (iname.name.len == 0) continue;
            const gop = try db.iface_impls.getOrPut(arena, cls);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            var duplicate = false;
            for (gop.value_ptr.items) |existing| {
                if (md.Name.eql(existing, iname)) {
                    duplicate = true;
                    break;
                }
            }
            if (!duplicate) try gop.value_ptr.append(arena, iname);
            if (!db.iface_base.contains(cls)) try db.iface_base.put(arena, cls, iname);
        }

        // ImplMap: global MethodDef row -> global ImplMap row.
        for (bundle.records) |*im| {
            if (im.kind != .ImplMap) continue;
            const member = im.handle("memberForwarded");
            if (member.table != @backingInt(ir.Table.MethodDef)) continue;
            const g_member = bundle.globalHandle(member) orelse continue;
            const gid = bundle.global(@backingInt(ir.Table.ImplMap), im.assembly, im.rid);
            try db.impl_map.put(arena, g_member, gid);
        }

        // ClassLayout: TypeDef -> packing size.
        for (bundle.records) |*cl| {
            if (cl.kind != .ClassLayout) continue;
            const parent = bundle.globalHandle(cl.handle("parent")) orelse continue;
            const packing: u32 = @intCast(cl.uint("packingSize"));
            try db.pack_map.put(arena, parent, packing);
        }

        // FieldLayout: Field -> explicit offset.
        for (bundle.records) |*fl| {
            if (fl.kind != .FieldLayout) continue;
            const field = bundle.globalHandle(fl.handle("parent")) orelse continue;
            const offset: u32 = @intCast(fl.uint("offset"));
            try db.field_offsets.put(arena, field, offset);
        }

        for (0..n) |i| db.resolveName(@intCast(i));
        try db.resolveArchValues();

        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            db.arch[i] = if (db.parent[i]) |p| db.arch[p] else db.archFromAttrs(i);
        }
        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            db.kind[i] = db.classify(i);
            if (db.kind[i] == .com) {
                if (db.iface_impls.get(i)) |bases| {
                    if (bases.items.len > 1) {
                        db.failures += 1;
                        db.diag.print(arena, "error: COM type {s} has {d} distinct InterfaceImpl bases; only a single inheritance edge is supported\n", .{ db.full[i], bases.items.len }) catch {};
                    }
                }
            }
        }
        for (0..n) |i| db.assignEmitName(@intCast(i));

        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            if (db.kind[i] == .skip) continue;
            const key = try std.fmt.allocPrint(arena, "{s}|{s}", .{ db.ns[i], db.full[i] });
            const gop = try db.key_map.getOrPut(arena, key);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(arena, i);
        }

        try db.computeEffectiveArch();
        try db.buildNamespaces();
        return db;
    }

    fn resolveName(self: *Db, td: u32) void {
        if (self.ns[td].len != 0 or self.short[td].len != 0) return;
        const rec = self.bundle.row(.TypeDef, td);
        const own = rec.str("name");
        self.short[td] = own;
        if (self.parent[td]) |p| {
            self.resolveName(p);
            self.ns[td] = self.ns[p];
            self.full[td] = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ self.full[p], own }) catch oom.fail();
            self.top[td] = self.top[p];
        } else {
            self.ns[td] = rec.str("namespace");
            self.full[td] = own;
            self.top[td] = td;
        }
    }

    fn resolveArchValues(self: *Db) !void {
        try self.arch_enum.put(self.arena, 0, 0);
        for (self.bundle.records) |*td| {
            if (td.kind != .TypeDef) continue;
            if (!std.mem.eql(u8, td.str("name"), "Architecture")) continue;
            const ns = td.str("namespace");
            if (!std.mem.endsWith(u8, ns, "Foundation.Metadata")) continue;
            const fr = self.fieldsOf(self.bundle.global(@backingInt(ir.Table.TypeDef), td.assembly, td.rid));
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = self.bundle.row(.Field, fi);
                if ((f.uint("attributes") & FIELD_ATTRIBUTE_LITERAL) == 0) continue;
                const fname = f.str("name");
                const const_idx = self.const_map.get(md.parentKey(@backingInt(ir.Table.Field), fi)) orelse continue;
                const c = self.bundle.row(.Constant, const_idx);
                const value = md.constUnsigned(c.valueNode("value"));
                const bits: u64 = if (std.mem.eql(u8, fname, "X86"))
                    ARCH_X86
                else if (std.mem.eql(u8, fname, "X64"))
                    ARCH_X64
                else if (std.mem.eql(u8, fname, "Arm64"))
                    ARCH_ARM64
                else if (std.mem.eql(u8, fname, "All"))
                    ARCH_ALL
                else
                    0;
                try self.arch_enum.put(self.arena, value, @intCast(bits));
            }
            return;
        }
    }

    fn archFromAttrs(self: *Db, td: u32) u8 {
        var result: u8 = ARCH_ALL;
        if (self.attrs.find(@backingInt(ir.Table.TypeDef), td, "SupportedArchitecture")) |a| {
            if (a.fixed.len > 0) {
                const bits: u8 = @intCast(a.fixed[0].asUint() & 7);
                if (bits != 0) result = bits;
            }
        }
        return result;
    }

    fn classify(self: *Db, td: u32) Kind {
        const rec = self.bundle.row(.TypeDef, td);
        const ns = self.ns[td];
        const name = self.short[td];
        if (std.mem.eql(u8, name, "<Module>")) return .skip;
        if (std.mem.eql(u8, name, "Apis")) return .skip;
        if (std.mem.eql(u8, ns, "Windows.Win32.Foundation.Metadata")) return .skip;
        if ((rec.uint("attributes") & TYPE_ATTRIBUTE_INTERFACE) != 0) return .com;
        const ext = self.bundle.nameOfHandle(rec.handle("baseType"));
        if (ext.is("System", "Enum")) return .enum_;
        if (ext.is("System", "MulticastDelegate")) return .delegate;
        if (ext.is("System", "ValueType")) {
            const is_typedef = self.attrs.has(@backingInt(ir.Table.TypeDef), td, "NativeTypedef") or
                self.attrs.has(@backingInt(ir.Table.TypeDef), td, "MetadataTypedef");
            if (!is_typedef) return .record;
            if (overrides.redirect(ns, name) != null) return .skip;
            if (self.attrs.has(@backingInt(ir.Table.TypeDef), td, "RAIIFree") or
                self.attrs.has(@backingInt(ir.Table.TypeDef), td, "InvalidHandleValue")) return .handle;
            const fr = self.fieldsOf(td);
            var inst: u32 = 0;
            var ptr_void = false;
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = self.bundle.row(.Field, fi);
                if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
                inst += 1;
                if (isPtrVoid(f.typeNode("signature"))) ptr_void = true;
            }
            if (inst == 1 and ptr_void) return .handle;
            return .typedef_alias;
        }
        return .skip;
    }

    fn archOfMethodAttr(self: *Db, mi: u32) u8 {
        if (self.attrs.find(@backingInt(ir.Table.MethodDef), mi, "SupportedArchitecture")) |a| {
            if (a.fixed.len > 0) {
                const bits: u8 = @intCast(a.fixed[0].asUint() & 7);
                if (bits != 0) return bits;
            }
        }
        return ARCH_ALL;
    }

    pub fn archOfMethod(self: *Db, mi: u32) u8 {
        return self.method_arch.get(mi) orelse self.archOfMethodAttr(mi);
    }

    fn maskOfType(self: *const Db, t: *const ir.Type) u8 {
        return switch (t.*) {
            .primitive => ARCH_ALL,
            .typedef, .typeref, .typespec => blk: {
                const n = self.bundle.nameOfType(t);
                const cands = self.lookup(n.ns, n.name);
                if (cands.len == 0) break :blk ARCH_ALL;
                var mask: u8 = 0;
                for (cands) |c| mask |= self.arch[c];
                break :blk mask;
            },
            .pointer => |p| self.maskOfType(p),
            .byref => |p| self.maskOfType(p),
            .szarray => |p| self.maskOfType(p),
            .pinned => |p| self.maskOfType(p),
            .array => |a| self.maskOfType(a.element),
            .modified => |m| self.maskOfType(m.unmodified),
            .genericInst => |g| blk: {
                var mask = self.maskOfType(g.generic);
                for (g.arguments) |a| mask &= self.maskOfType(a);
                break :blk mask;
            },
            .genericTypeParam, .genericMethodParam => ARCH_ALL,
            .serializedType => ARCH_ALL,
            .systemType => ARCH_ALL,
            .functionPointer => |m| blk: {
                var mask = self.maskOfType(m.return_type);
                for (m.parameter_types) |p| mask &= self.maskOfType(p);
                break :blk mask;
            },
        };
    }

    fn methodDepsMask(self: *Db, mi: u32) u8 {
        const m = self.bundle.row(.MethodDef, mi);
        const ms = m.methodSig("signature");
        var mask = self.maskOfType(ms.return_type);
        for (ms.parameter_types) |p| mask &= self.maskOfType(p);
        return mask;
    }

    fn computeEffectiveArch(self: *Db) !void {
        const mcount = self.bundle.count(.MethodDef);
        var mi: u32 = 0;
        while (mi < mcount) : (mi += 1) try self.method_arch.put(self.arena, mi, self.archOfMethodAttr(mi));
        var changed = true;
        while (changed) {
            changed = false;
            const n = self.bundle.count(.TypeDef);
            var td: u32 = 0;
            while (td < n) : (td += 1) {
                var mask = self.arch[td];
                const fr = self.fieldsOf(td);
                var fi = fr.start;
                while (fi < fr.limit) : (fi += 1) {
                    const f = self.bundle.row(.Field, fi);
                    if ((f.uint("attributes") & (FIELD_ATTRIBUTE_LITERAL | FIELD_ATTRIBUTE_STATIC)) != 0) continue;
                    mask &= self.maskOfType(f.typeNode("signature"));
                }
                if (!std.mem.eql(u8, self.short[td], "Apis")) {
                    const mr = self.methodsOf(td);
                    var m = mr.start;
                    while (m < mr.limit) : (m += 1) {
                        const cur = self.method_arch.get(m) orelse ARCH_ALL;
                        var mmask = cur & self.arch[td];
                        mmask &= self.methodDepsMask(m);
                        if (mmask != cur) {
                            try self.method_arch.put(self.arena, m, mmask);
                            changed = true;
                        }
                        mask &= mmask;
                    }
                }
                if (mask != self.arch[td]) {
                    self.arch[td] = mask;
                    changed = true;
                }
            }
            mi = 0;
            while (mi < mcount) : (mi += 1) {
                const cur = self.method_arch.get(mi) orelse ARCH_ALL;
                const nm = cur & self.methodDepsMask(mi);
                if (nm != cur) {
                    try self.method_arch.put(self.arena, mi, nm);
                    changed = true;
                }
            }
        }
    }

    fn assignEmitName(self: *Db, td: u32) void {
        if (self.emit_name[td].len != 0) return;
        if (self.parent[td]) |p| {
            self.assignEmitName(p);
            var cand: []const u8 = self.short[td];
            var suffix: u32 = 2;
            while (self.nestedNameConflict(td, p, cand)) : (suffix += 1) {
                cand = std.fmt.allocPrint(self.arena, "{s}_{d}", .{ self.short[td], suffix }) catch oom.fail();
            }
            self.emit_name[td] = cand;
        } else {
            self.emit_name[td] = self.short[td];
        }
    }

    fn nestedNameConflict(self: *Db, td: u32, p: u32, cand: []const u8) bool {
        var a: ?u32 = p;
        while (a) |x| {
            if (std.mem.eql(u8, self.emit_name[x], cand)) return true;
            a = self.parent[x];
        }
        for (self.children[p]) |sib| {
            if (sib == td) continue;
            if (self.emit_name[sib].len != 0 and std.mem.eql(u8, self.emit_name[sib], cand)) return true;
        }
        return false;
    }

    pub fn lookup(self: *const Db, ns: []const u8, name: []const u8) []const u32 {
        var buf: [512]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}|{s}", .{ ns, name }) catch return &.{};
        if (self.key_map.get(key)) |list| return list.items;
        return &.{};
    }

    pub fn isPointerLike(self: *const Db, ns: []const u8, name: []const u8) bool {
        const cands = self.lookup(ns, name);
        if (cands.len == 0) return false;
        return switch (self.kind[cands[0]]) {
            .handle, .delegate, .com => true,
            else => false,
        };
    }

    /// COM declarations are pointer-sized extern unions, unlike handle/delegate
    /// aliases whose declaration already spells a pointer.
    pub fn isCom(self: *const Db, ns: []const u8, name: []const u8) bool {
        const cands = self.lookup(ns, name);
        return cands.len != 0 and self.kind[cands[0]] == .com;
    }

    fn buildNamespaces(self: *Db) !void {
        var set: std.StringHashMapUnmanaged(void) = .{};
        var i: u32 = 0;
        const n = self.bundle.count(.TypeDef);
        while (i < n) : (i += 1) {
            if (self.parent[i] != null) continue;
            const k = self.kind[i];
            const is_apis = std.mem.eql(u8, self.short[i], "Apis");
            if (k == .skip and !is_apis) continue;
            try self.ensureNamespace(&set, self.ns[i]);
        }
        var it = set.keyIterator();
        var extra: std.ArrayListUnmanaged([]const u8) = .empty;
        while (it.next()) |k| {
            var cur = k.*;
            while (std.mem.lastIndexOfScalar(u8, cur, '.')) |dot| {
                cur = cur[0..dot];
                if (cur.len <= naming.win32_prefix.len - 1) break;
                try extra.append(self.arena, try self.arena.dupe(u8, cur));
            }
        }
        for (extra.items) |e| {
            if (!set.contains(e)) try set.put(self.arena, e, {});
        }
        var infos: std.ArrayListUnmanaged(NsInfo) = .empty;
        var sit = set.keyIterator();
        while (sit.next()) |k| {
            try infos.append(self.arena, .{ .full = k.*, .path = naming.namespacePath(self.arena, k.*) });
        }
        std.mem.sort(NsInfo, infos.items, {}, struct {
            fn less(_: void, a: NsInfo, b: NsInfo) bool {
                return std.mem.lessThan(u8, a.full, b.full);
            }
        }.less);
        self.namespaces = infos.items;
        for (self.namespaces, 0..) |*nsi, idx| try self.ns_map.put(self.arena, nsi.full, @intCast(idx));
        for (self.namespaces, 0..) |*nsi, idx| {
            if (std.mem.lastIndexOfScalar(u8, nsi.full, '.')) |dot| {
                if (self.ns_map.get(nsi.full[0..dot])) |pidx| {
                    try self.namespaces[pidx].children.append(self.arena, @intCast(idx));
                }
            }
        }
        i = 0;
        while (i < n) : (i += 1) {
            if (self.parent[i] != null) continue;
            if (self.kind[i] != .skip) {
                if (self.ns_map.get(self.ns[i])) |nidx| try self.namespaces[nidx].decl_types.append(self.arena, i);
            }
            if (std.mem.eql(u8, self.short[i], "Apis")) {
                if (self.ns_map.get(self.ns[i])) |nidx| {
                    self.namespaces[nidx].apis_td = i;
                    const mr = self.methodsOf(i);
                    if (mr.limit > mr.start) self.namespaces[nidx].has_functions = true;
                    const fr = self.fieldsOf(i);
                    if (fr.limit > fr.start) self.namespaces[nidx].has_constants = true;
                }
            }
        }
    }

    fn ensureNamespace(self: *Db, set: *std.StringHashMapUnmanaged(void), full: []const u8) !void {
        if (set.contains(full)) return;
        const copy = try self.arena.dupe(u8, full);
        try set.put(self.arena, copy, {});
    }
};

pub fn isPtrVoid(t: *const ir.Type) bool {
    var p = t;
    while (p.* == .modified) p = p.modified.unmodified;
    if (p.* != .pointer) return false;
    var c = p.pointer;
    while (c.* == .modified) c = c.modified.unmodified;
    const prim = ir.typePrim(c);
    return prim != null and prim.? == .void_;
}
