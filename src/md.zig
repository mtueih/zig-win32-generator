// SPDX-License-Identifier: ISC
const std = @import("std");
const winmd = @import("winmd");

/// Loaded winmd metadata + lookup helpers shared by all generator stages.
pub const Context = struct {
    arena: std.mem.Allocator,
    content: []const u8,
    meta_off: u64,
    tables: winmd.Tables,
    strings: ?[]const u8,
    blobs: ?[]const u8,
    guid_heap: ?[]const u8,
    /// MethodDef row index -> owning TypeDef row index (maxInt(u32) when unknown).
    method_owner: []u32 = &.{},

    pub fn load(arena: std.mem.Allocator, io: std.Io, path: []const u8) !Context {
        const content = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |err| {
            std.debug.print("win32zig: cannot read '{s}': {s}\n", .{ path, @errorName(err) });
            return error.ReadFailed;
        };
        var e1: winmd.MetadataError = undefined;
        const meta_off = winmd.locateMetadata(&e1, content) catch {
            std.debug.print("win32zig: locateMetadata failed: {s}\n", .{@errorName(e1)});
            return error.BadWinmd;
        };
        var e2: winmd.MetadataError = undefined;
        const streams = winmd.parseStreams(&e2, content, meta_off) catch {
            std.debug.print("win32zig: parseStreams failed: {s}\n", .{@errorName(e2)});
            return error.BadWinmd;
        };
        const ts = streams.tables orelse {
            std.debug.print("win32zig: winmd has no tables stream\n", .{});
            return error.BadWinmd;
        };
        var e3: winmd.MetadataError = undefined;
        const tables = winmd.parseTables(&e3, content, meta_off + ts.offset) catch {
            std.debug.print("win32zig: parseTables failed: {s}\n", .{@errorName(e3)});
            return error.BadWinmd;
        };
        const strings: ?[]const u8 = if (streams.strings) |s| content[@intCast(meta_off + s.offset)..][0..s.size] else null;
        const blobs: ?[]const u8 = if (streams.blob) |b| content[@intCast(meta_off + b.offset)..][0..b.size] else null;
        const guid_heap: ?[]const u8 = if (streams.guid) |g| content[@intCast(meta_off + g.offset)..][0..g.size] else null;

        var ctx: Context = .{
            .arena = arena,
            .content = content,
            .meta_off = meta_off,
            .tables = tables,
            .strings = strings,
            .blobs = blobs,
            .guid_heap = guid_heap,
        };
        try ctx.buildMethodOwners();
        return ctx;
    }

    fn buildMethodOwners(self: *Context) !void {
        const n = self.tables.row_counts.MethodDef;
        const owners = try self.arena.alloc(u32, n);
        @memset(owners, std.math.maxInt(u32));
        var ti: u32 = 0;
        while (ti < self.tables.row_counts.TypeDef) : (ti += 1) {
            const range = self.tables.typeDefRange(ti, .methods);
            var m = range.start;
            while (m < range.limit) : (m += 1) owners[m] = ti;
        }
        self.method_owner = owners;
    }

    pub fn str(self: *const Context, idx: winmd.StringHeapIndex) []const u8 {
        return winmd.getString(self.strings, idx) orelse "";
    }

    pub fn blob(self: *const Context, idx: winmd.BlobHeapIndex) []const u8 {
        return winmd.getBlob(self.blobs, idx) orelse "";
    }

    pub fn typeDefName(self: *const Context, idx: u32) Name {
        const td = self.tables.row(.TypeDef, idx);
        return .{ .ns = self.str(td.namespace), .name = self.str(td.name) };
    }

    pub fn typeRefName(self: *const Context, idx: u32) Name {
        const tr = self.tables.row(.TypeRef, idx);
        const name = self.str(tr.name);
        if (tr.resolution_scope.table == .TypeRef) {
            if (tr.resolution_scope.index.asIndex()) |parent_idx| {
                const parent = self.typeRefName(@intCast(parent_idx));
                return .{ .ns = parent.ns, .name = tryNameJoin(self.arena, parent.name, name) };
            }
        }
        return .{ .ns = self.str(tr.namespace), .name = name };
    }

    pub fn typeKind(t: winmd.Type) TableKind {
        const raw: u2 = @intCast(@intFromEnum(t.table));
        return switch (raw) {
            0 => .typedef,
            1 => .typeref,
            2 => .typespec,
            3 => .invalid,
        };
    }

    /// Resolve a TypeDefOrRef coded index (as stored in a `winmd.Type`).
    pub fn typeName(self: *const Context, t: winmd.Type) ?Name {
        const idx = t.index.asIndex() orelse return null;
        return switch (Context.typeKind(t)) {
            .typedef => self.typeDefName(@intCast(idx)),
            .typeref => self.typeRefName(@intCast(idx)),
            else => null,
        };
    }
};

pub const TableKind = enum { typedef, typeref, typespec, invalid };

pub const Name = struct {
    ns: []const u8,
    name: []const u8,

    pub fn eql(a: Name, b: Name) bool {
        return std.mem.eql(u8, a.ns, b.ns) and std.mem.eql(u8, a.name, b.name);
    }
    pub fn is(a: Name, ns: []const u8, name: []const u8) bool {
        return std.mem.eql(u8, a.ns, ns) and std.mem.eql(u8, a.name, name);
    }
};

pub fn tryNameJoin(arena: std.mem.Allocator, a: []const u8, b: []const u8) []const u8 {
    return std.mem.concat(arena, u8, &.{ a, ".", b }) catch @panic("oom");
}

/// Key packing for "parent token" lookups (CustomAttr etc.).
pub fn parentKey(table_raw: u32, index: u32) u64 {
    return (@as(u64, table_raw) << 32) | @as(u64, index);
}

/// One or more winmd files viewed as a single metadata surface.
///
/// Row ids crossing stage boundaries are "global": for every table, assembly A's
/// rows occupy [base(A), base(A) + count(A)) and the next assembly follows.
/// Use `localOf`/`ctxOf`/`row` to reach the owning Context.
pub const Bundle = struct {
    arena: std.mem.Allocator,
    ctxs: []Context,
    /// bases[asm][@intFromEnum(winmd.Table)] = first global row id of that table.
    bases: [][]u32,

    pub fn loadMany(arena: std.mem.Allocator, io: std.Io, paths: []const []const u8) !Bundle {
        const ctxs = try arena.alloc(Context, paths.len);
        for (paths, 0..) |path, i| ctxs[i] = try Context.load(arena, io, path);
        const bases = try arena.alloc([]u32, paths.len);
        for (0..paths.len) |a| {
            const base_row = try arena.alloc(u32, 64);
            @memset(base_row, 0);
            bases[a] = base_row;
            if (a > 0) {
                inline for (std.meta.tags(winmd.Table)) |t| {
                    bases[a][@intFromEnum(t)] = bases[a - 1][@intFromEnum(t)] + countIn(&ctxs[a - 1], t);
                }
            }
        }
        return .{ .arena = arena, .ctxs = ctxs, .bases = bases };
    }

    fn countIn(ctx: *const Context, table: winmd.Table) u32 {
        return switch (table) {
            inline else => |t| @field(ctx.tables.row_counts, @tagName(t)),
        };
    }

    pub fn count(self: *const Bundle, table: winmd.Table) u32 {
        var total: u32 = 0;
        for (self.ctxs) |*c| total += countIn(c, table);
        return total;
    }

    pub fn global(self: *const Bundle, table: winmd.Table, asm_id: usize, local: u32) u32 {
        return self.bases[asm_id][@intFromEnum(table)] + local;
    }

    pub fn asmOf(self: *const Bundle, table: winmd.Table, gid: u32) usize {
        for (0..self.ctxs.len) |a| {
            const start = self.bases[a][@intFromEnum(table)];
            if (gid < start + countIn(&self.ctxs[a], table)) return a;
        }
        @panic("global row id out of range");
    }

    pub fn localOf(self: *const Bundle, table: winmd.Table, gid: u32) u32 {
        const a = self.asmOf(table, gid);
        return gid - self.bases[a][@intFromEnum(table)];
    }

    pub fn ctxOf(self: *const Bundle, table: winmd.Table, gid: u32) *Context {
        return &self.ctxs[self.asmOf(table, gid)];
    }

    pub fn row(self: *const Bundle, comptime table: winmd.Table, gid: u32) winmd.Row(table) {
        const a = self.asmOf(table, gid);
        return self.ctxs[a].tables.row(table, gid - self.bases[a][@intFromEnum(table)]);
    }

    /// Map a CustomAttr parent table number (attr.ParentTable) + local index to a
    /// global row id of the corresponding winmd table.
    pub fn parentGlobal(self: *const Bundle, parent_raw: u32, asm_id: usize, local: u32) ?u32 {
        const t: winmd.Table = switch (parent_raw) {
            0 => .MethodDef,
            1 => .Field,
            2 => .TypeRef,
            3 => .TypeDef,
            4 => .Param,
            5 => .InterfaceImpl,
            6 => .MemberRef,
            7 => .Module,
            9 => .Property,
            10 => .Event,
            11 => .StandAloneSig,
            12 => .ModuleRef,
            13 => .TypeSpec,
            14 => .Assembly,
            15 => .AssemblyRef,
            16 => .File,
            17 => .ExportedType,
            18 => .ManifestResource,
            19 => .GenericParam,
            20 => .GenericParamConstraint,
            21 => .MethodSpec,
            else => return null,
        };
        return self.global(t, asm_id, local);
    }

    /// ConstantParent.Table raw value (Field=0, Param=1, Property=2) -> global id.
    pub fn constantParentGlobal(self: *const Bundle, parent_raw: u32, asm_id: usize, local: u32) ?u32 {
        const t: winmd.Table = switch (parent_raw) {
            0 => .Field,
            1 => .Param,
            2 => .Property,
            else => return null,
        };
        return self.global(t, asm_id, local);
    }
};
