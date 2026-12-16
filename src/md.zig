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
            std.debug.print("win32zig: locateMetadata failed: {f}\n", .{e1});
            return error.BadWinmd;
        };
        var e2: winmd.MetadataError = undefined;
        const streams = winmd.parseStreams(&e2, content, meta_off) catch {
            std.debug.print("win32zig: parseStreams failed: {f}\n", .{e2});
            return error.BadWinmd;
        };
        const ts = streams.tables orelse {
            std.debug.print("win32zig: winmd has no tables stream\n", .{});
            return error.BadWinmd;
        };
        var e3: winmd.MetadataError = undefined;
        const tables = winmd.parseTables(&e3, content, meta_off + ts.offset) catch {
            std.debug.print("win32zig: parseTables failed: {f}\n", .{e3});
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
