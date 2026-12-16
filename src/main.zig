// SPDX-License-Identifier: ISC
const std = @import("std");
const md = @import("md.zig");
const attr = @import("attr.zig");
const lower = @import("lower.zig");
const emit = @import("emit.zig");

const global = struct {
    var arena_inst: std.heap.ArenaAllocator = undefined;
    var arena: std.mem.Allocator = undefined;
};

pub fn main(init: std.process.Init.Minimal) !void {
    global.arena_inst = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    global.arena = global.arena_inst.allocator();
    const arena = global.arena;

    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();

    var it = try init.args.iterateAllocator(arena);
    _ = it.skip();
    const winmd_path = it.next() orelse {
        std.debug.print("usage: win32zig <winmd-path> [--out <dir>] [--version <metadata-version>] [--find <TypeName>]\n" ++
            "  default --out is ../win32 (the sibling win32 library project)\n", .{});
        std.process.exit(1);
    };

    var out_dir: []const u8 = "../win32";
    var version: []const u8 = "71.0.45-preview";
    var find_name: ?[]const u8 = null;
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--out")) {
            out_dir = it.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--version")) {
            version = it.next() orelse return error.MissingValue;
        } else if (std.mem.eql(u8, arg, "--find")) {
            find_name = it.next() orelse return error.MissingValue;
        }
    }

    const ctx = try md.Context.load(arena, io, winmd_path);
    var attr_diag: std.ArrayList(u8) = .empty;
    const attrs = try attr.build(arena, &ctx, &attr_diag);
    var db = try lower.Db.build(arena, &ctx, attrs);
    try db.diag.appendSlice(arena, attr_diag.items);

    if (find_name) |fname| {
        for (0..ctx.tables.row_counts.TypeDef) |i_u| {
            const i: u32 = @intCast(i_u);
            if (std.mem.indexOf(u8, db.short[i], fname) == null) continue;
            std.debug.print("TypeDef {d}: ns={s} full={s} kind={t} parent={?d} top={d} arch={d} emit_name={s}\n", .{ i, db.ns[i], db.full[i], db.kind[i], db.parent[i], db.top[i], db.arch[i], db.emit_name[i] });
            for (db.attrs.attrsFor(.TypeDef, i)) |*a| std.debug.print("   attr {s} fixed={d} named={d}\n", .{ a.simple, a.fixed.len, a.named.len });
            std.debug.print("   fields={d} children={d}\n", .{ ctx.tables.typeDefRange(i, .fields).count(), db.children[i].len });
        }
        return;
    }
    const zig_version_raw = try std.Io.Dir.cwd().readFileAlloc(io, "zig-version.txt", arena, .unlimited);
    const zig_version = std.mem.trim(u8, zig_version_raw, " \r\n\t");
    const opts: emit.Options = .{
        .out_dir = out_dir,
        .metadata_version = version,
        .zig_version = zig_version,
        .runtime_file = "runtime/zig.zig",
        .template_dir = "templates",
    };
    const stats = try emit.generate(arena, io, &db, opts);

    std.debug.print(
        "win32zig: generated {s}\n" ++
            "  namespaces      = {d}\n" ++
            "  enums           = {d}\n" ++
            "  records         = {d}\n" ++
            "  coms           = {d}\n" ++
            "  delegates       = {d}\n" ++
            "  handles         = {d}\n" ++
            "  aliases         = {d}\n" ++
            "  functions       = {d}\n" ++
            "  constants       = {d}\n" ++
            "  arch_variants   = {d}\n" ++
            "  collisions      = {d}\n" ++
            "  warnings        = {d}\n" ++
            "  attr_decode_failures = {d}\n",
        .{
            out_dir,
            db.namespaces.len,
            stats.enums,
            stats.records,
            stats.coms,
            stats.delegates,
            stats.handles,
            stats.aliases,
            stats.functions,
            stats.constants,
            stats.arch_variants,
            stats.collisions,
            stats.warnings,
            db.attrs.failed,
        },
    );
    if (stats.collisions != 0) {
        std.debug.print("win32zig: {d} name collisions recorded (see GENERATION_REPORT.txt)\n", .{stats.collisions});
    }
}
