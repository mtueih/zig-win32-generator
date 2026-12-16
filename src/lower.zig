// SPDX-License-Identifier: ISC
const std = @import("std");
const winmd = @import("winmd");
const md = @import("md.zig");
const attr = @import("attr.zig");
const sig = @import("sig.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");

pub const ARCH_X86: u8 = 1;
pub const ARCH_X64: u8 = 2;
pub const ARCH_ARM64: u8 = 4;
pub const ARCH_ALL: u8 = 7;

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
    /// top-level, emittable TypeDef rows owned by this namespace, in metadata order
    decl_types: std.ArrayListUnmanaged(u32) = .empty,
    has_functions: bool = false,
    has_constants: bool = false,
    /// the synthetic `Apis` TypeDef row, if any
    apis_td: ?u32 = null,
};

pub const Db = struct {
    arena: std.mem.Allocator,
    ctx: *const md.Context,
    attrs: attr.AttrMap,
    arch: []u8,
    kind: []Kind,
    full: [][]const u8,
    ns: [][]const u8,
    short: [][]const u8,
    /// Name used when emitting this type in its container (nested types get a suffix when
    /// their name would collide with an ancestor's declaration).
    emit_name: [][]const u8,
    parent: []?u32,
    top: []u32,
    children: [][]u32,
    /// "ns|fullName" -> TypeDef rows (several when architecture variants exist)
    key_map: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(u32)) = .{},
    namespaces: []NsInfo = &.{},
    ns_map: std.StringHashMapUnmanaged(u32) = .{},
    arch_enum: std.AutoHashMapUnmanaged(u64, u8) = .{},
    /// (ConstantParent table raw, parent index) -> Constant row
    const_map: std.AutoHashMapUnmanaged(u64, u32) = .{},
    /// MethodDef row -> ImplMap row
    impl_map: std.AutoHashMapUnmanaged(u32, u32) = .{},
    /// COM TypeDef row -> first implemented interface name
    iface_base: std.AutoHashMapUnmanaged(u32, md.Name) = .{},
    /// TypeDef row -> ClassLayout packing size
    pack_map: std.AutoHashMapUnmanaged(u32, u32) = .{},
    /// Field row -> explicit FieldLayout offset
    field_offsets: std.AutoHashMapUnmanaged(u32, u32) = .{},
    diag: std.ArrayList(u8) = .empty,

    pub fn build(arena: std.mem.Allocator, ctx: *const md.Context, attrs: attr.AttrMap) !Db {
        const n = ctx.tables.row_counts.TypeDef;
        var db: Db = .{
            .arena = arena,
            .ctx = ctx,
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

        // nested relation
        var child_lists = try arena.alloc(std.ArrayListUnmanaged(u32), n);
        for (child_lists) |*c| c.* = .empty;
        var nc_i: u32 = 0;
        while (nc_i < ctx.tables.row_counts.NestedClass) : (nc_i += 1) {
            const nc = ctx.tables.row(.NestedClass, @intCast(nc_i));
            const nested = nc.nested.asIndex() orelse continue;
            const enclosing = nc.enclosing.asIndex() orelse continue;
            db.parent[@intCast(nested)] = @intCast(enclosing);
            try child_lists[@intCast(enclosing)].append(arena, @intCast(nested));
        }
        for (child_lists, 0..) |c, i| {
            db.children[i] = c.items;
        }

        // constant lookup: (table, parent index) -> Constant row
        var ci: u32 = 0;
        while (ci < ctx.tables.row_counts.Constant) : (ci += 1) {
            const c = ctx.tables.row(.Constant, @intCast(ci));
            const pidx = c.parent.index.asIndex() orelse continue;
            try db.const_map.put(arena, md.parentKey(@intFromEnum(c.parent.table), @intCast(pidx)), @intCast(ci));
        }

        // InterfaceImpl: class -> first interface name
        var ii_i: u32 = 0;
        while (ii_i < ctx.tables.row_counts.InterfaceImpl) : (ii_i += 1) {
            const ii = ctx.tables.row(.InterfaceImpl, @intCast(ii_i));
            if (ii.class.asIndex() == null) continue;
            const cls = ii.class.asIndex().?;
            if (db.iface_base.contains(cls)) continue;
            if (ctx.typeName(ii.interface)) |iname| {
                if (iname.name.len > 0) {
                    try db.iface_base.put(arena, cls, iname);
                }
            }
        }
        // ImplMap: method row -> ImplMap row
        var im_i: u32 = 0;
        while (im_i < ctx.tables.row_counts.ImplMap) : (im_i += 1) {
            const im = ctx.tables.row(.ImplMap, @intCast(im_i));
            if (im.member_forwarded.table != .MethodDef) continue;
            const midx = im.member_forwarded.index.asIndex() orelse continue;
            try db.impl_map.put(arena, @intCast(midx), @intCast(im_i));
        }
        // ClassLayout: TypeDef row -> packing size
        var cl_i: u32 = 0;
        while (cl_i < ctx.tables.row_counts.ClassLayout) : (cl_i += 1) {
            const cl = ctx.tables.row(.ClassLayout, @intCast(cl_i));
            const pidx = cl.parent.asIndex() orelse continue;
            try db.pack_map.put(arena, @intCast(pidx), cl.packing_size);
        }
        // FieldLayout: field row -> offset
        var fl_i: u32 = 0;
        while (fl_i < ctx.tables.row_counts.FieldLayout) : (fl_i += 1) {
            const fl = ctx.tables.row(.FieldLayout, @intCast(fl_i));
            const fidx = fl.field.asIndex() orelse continue;
            try db.field_offsets.put(arena, @intCast(fidx), fl.offset);
        }

        // names + top
        for (0..n) |i| db.resolveName(@intCast(i));

        // architecture enum values (Windows.Win32.Foundation.Metadata.Architecture)
        try db.resolveArchValues();

        // arch + kind
        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            if (db.parent[i] == null) {
                db.arch[i] = db.archFromAttrs(i);
            } else {
                db.arch[i] = db.arch[db.parent[i].?];
            }
        }
        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            db.kind[i] = db.classify(i);
        }

        // emit names for nested types (avoid collisions with ancestor declarations)
        for (0..n) |i| db.assignEmitName(@intCast(i));

        // key map
        for (0..n) |i_u| {
            const i: u32 = @intCast(i_u);
            if (db.kind[i] == .skip) continue;
            const key = try std.fmt.allocPrint(arena, "{s}|{s}", .{ db.ns[i], db.full[i] });
            const gop = try db.key_map.getOrPut(arena, key);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(arena, i);
        }

        try db.buildNamespaces();
        return db;
    }

    fn resolveName(self: *Db, td: u32) void {
        if (self.ns[td].len != 0 or self.short[td].len != 0) return; // already computed
        const row = self.ctx.tables.row(.TypeDef, td);
        const own = self.ctx.str(row.name);
        self.short[td] = own;
        if (self.parent[td]) |p| {
            self.resolveName(p);
            self.ns[td] = self.ns[p];
            self.full[td] = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ self.full[p], own }) catch @panic("oom");
            self.top[td] = self.top[p];
        } else {
            self.ns[td] = self.ctx.str(row.namespace);
            self.full[td] = own;
            self.top[td] = td;
        }
    }

    fn resolveArchValues(self: *Db) !void {
        // defaults in case metadata changes
        try self.arch_enum.put(self.arena, 0, 0);
        var i: u32 = 0;
        while (i < self.ctx.tables.row_counts.TypeDef) : (i += 1) {
            const row = self.ctx.tables.row(.TypeDef, i);
            const ns = self.ctx.str(row.namespace);
            const name = self.ctx.str(row.name);
            if (!std.mem.eql(u8, name, "Architecture")) continue;
            if (!std.mem.endsWith(u8, ns, "Foundation.Metadata")) continue;
            // literal fields
            const fr = self.ctx.tables.typeDefRange(i, .fields);
            var fi = fr.start;
            while (fi < fr.limit) : (fi += 1) {
                const f = self.ctx.tables.row(.Field, fi);
                if (!f.attributes.literal) continue;
                const fname = self.ctx.str(f.name);
                const const_idx = self.const_map.get(md.parentKey(@intCast(0), fi)) orelse continue;
                const c = self.ctx.tables.row(.Constant, const_idx);
                const vb = self.ctx.blob(c.value);
                const v = readConstUnsigned(vb);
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
                try self.arch_enum.put(self.arena, v, @intCast(bits));
            }
            return;
        }
    }

    fn archFromAttrs(self: *Db, td: u32) u8 {
        var result: u8 = ARCH_ALL;
        if (self.attrs.find(.TypeDef, td, "SupportedArchitecture")) |a| {
            if (a.fixed.len > 0) {
                // Architecture is a flags enum: X86=1, X64=2, Arm64=4 (combined values occur).
                const bits: u8 = @intCast(a.fixed[0].asUint() & 7);
                if (bits != 0) result = bits;
            }
        }
        return result;
    }

    fn classify(self: *Db, td: u32) Kind {
        const ctx = self.ctx;
        if (td == 0) return .skip;
        const row = ctx.tables.row(.TypeDef, td);
        const ns = self.ns[td];
        const name = self.short[td];
        if (std.mem.eql(u8, name, "<Module>")) return .skip;
        if (std.mem.eql(u8, name, "Apis")) return .skip;
        if (std.mem.eql(u8, ns, "Windows.Win32.Foundation.Metadata")) return .skip;
        if (row.attributes.interface) return .com;
        const ext = ctx.typeName(row.extends) orelse return .skip;
        if (ext.is("System", "Enum")) return .enum_;
        if (ext.is("System", "MulticastDelegate")) return .delegate;
        if (ext.is("System", "ValueType")) {
            const is_typedef = self.attrs.has(.TypeDef, td, "NativeTypedef") or self.attrs.has(.TypeDef, td, "MetadataTypedef");
            if (!is_typedef) return .record;
            if (overrides.redirect(ns, name) != null) return .skip;
            if (self.attrs.has(.TypeDef, td, "RAIIFree") or self.attrs.has(.TypeDef, td, "InvalidHandleValue")) return .handle;
            // single pointer-to-void field -> handle
            const fr = ctx.tables.typeDefRange(td, .fields);
            var inst: u32 = 0;
            var fi = fr.start;
            var ptr_void = false;
            while (fi < fr.limit) : (fi += 1) {
                const f = ctx.tables.row(.Field, fi);
                if (f.attributes.literal or f.attributes.static) continue;
                inst += 1;
                if (sig.decodeField(self.arena, ctx, ctx.blob(f.signature))) |t| {
                    if (isPtrVoid(t)) ptr_void = true;
                } else |_| {}
            }
            if (inst == 1 and ptr_void) return .handle;
            return .typedef_alias;
        }
        return .skip;
    }

    /// Architecture mask for a MethodDef (from its SupportedArchitecture attribute).
    pub fn archOfMethod(self: *Db, mi: u32) u8 {
        if (self.attrs.find(.MethodDef, mi, "SupportedArchitecture")) |a| {
            if (a.fixed.len > 0) {
                const bits: u8 = @intCast(a.fixed[0].asUint() & 7);
                if (bits != 0) return bits;
            }
        }
        return ARCH_ALL;
    }

    fn assignEmitName(self: *Db, td: u32) void {
        if (self.emit_name[td].len != 0) return;
        if (self.parent[td]) |p| {
            self.assignEmitName(p);
            var cand: []const u8 = self.short[td];
            var suffix: u32 = 2;
            while (self.nestedNameConflict(td, p, cand)) : (suffix += 1) {
                cand = std.fmt.allocPrint(self.arena, "{s}_{d}", .{ self.short[td], suffix }) catch @panic("oom");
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
            .handle, .delegate => true,
            else => false,
        };
    }

    fn buildNamespaces(self: *Db) !void {
        var set: std.StringHashMapUnmanaged(void) = .{};
        var i: u32 = 0;
        while (i < self.ctx.tables.row_counts.TypeDef) : (i += 1) {
            if (self.parent[i] != null) continue;
            const k = self.kind[i];
            const is_apis = std.mem.eql(u8, self.short[i], "Apis");
            if (k == .skip and !is_apis) continue;
            try self.ensureNamespace(&set, self.ns[i]);
        }
        // ancestors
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
            if (!set.contains(e)) {
                try set.put(self.arena, e, {});
            }
        }
        // Build NsInfo list sorted by full name.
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
        for (self.namespaces, 0..) |*nsi, idx| {
            try self.ns_map.put(self.arena, nsi.full, @intCast(idx));
        }
        // children
        for (self.namespaces, 0..) |*nsi, idx| {
            if (std.mem.lastIndexOfScalar(u8, nsi.full, '.')) |dot| {
                const parent_name = nsi.full[0..dot];
                if (self.ns_map.get(parent_name)) |pidx| {
                    try self.namespaces[pidx].children.append(self.arena, @intCast(idx));
                }
            }
        }
        // decl types
        i = 0;
        while (i < self.ctx.tables.row_counts.TypeDef) : (i += 1) {
            if (self.parent[i] != null) continue;
            if (self.kind[i] != .skip) {
                if (self.ns_map.get(self.ns[i])) |nidx| {
                    try self.namespaces[nidx].decl_types.append(self.arena, i);
                }
            }
            // Apis
            if (std.mem.eql(u8, self.short[i], "Apis")) {
                if (self.ns_map.get(self.ns[i])) |nidx| {
                    self.namespaces[nidx].apis_td = i;
                    const mr = self.ctx.tables.typeDefRange(i, .methods);
                    if (mr.count() > 0) self.namespaces[nidx].has_functions = true;
                    const fr = self.ctx.tables.typeDefRange(i, .fields);
                    if (fr.count() > 0) self.namespaces[nidx].has_constants = true;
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

pub fn isPtrVoid(t: *const sig.Type) bool {
    var p = t;
    while (p.* == .cmod) p = p.cmod.child;
    if (p.* != .ptr) return false;
    var c = p.ptr;
    while (c.* == .cmod) c = c.cmod.child;
    return c.* == .prim and c.prim == .void_;
}

/// Read an unsigned little-endian value of 1, 2, 4 or 8 bytes (ECMA-335 Constant blobs).
pub fn readConstUnsigned(bytes: []const u8) u64 {
    return switch (bytes.len) {
        1 => bytes[0],
        2 => std.mem.readInt(u16, bytes[0..2], .little),
        4 => std.mem.readInt(u32, bytes[0..4], .little),
        8 => std.mem.readInt(u64, bytes[0..8], .little),
        else => 0,
    };
}
