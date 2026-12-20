// SPDX-License-Identifier: ISC
const std = @import("std");
const ir = @import("ir.zig");
const lower = @import("lower.zig");
const emit = @import("emit.zig");
const oom = @import("oom.zig");

const global = struct {
    var arena_inst: std.heap.ArenaAllocator = undefined;
    var arena: std.mem.Allocator = undefined;
};

fn usage() noreturn {
    std.debug.print(
        "usage: win32zig --ir <dir> --out <library-dir> [--api-report <path>] [--generation-report <path>] [--find <TypeName>]\n" ++
            "  --ir                 directory containing manifest.json and records.jsonl\n" ++
            "  --out                destination library root (writes only src/**)\n" ++
            "  --api-report         optional JSON API inventory outside the library tree\n" ++
            "  --generation-report  optional JSON generation report outside the library tree\n" ++
            "  --abi-manifest       optional JSON ABI manifest outside the library tree\n" ++
            "  --find               print matching TypeDefs from the IR and exit\n",
        .{},
    );
    std.process.exit(1);
}

pub fn main(init: std.process.Init.Minimal) !void {
    global.arena_inst = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    global.arena = global.arena_inst.allocator();
    const arena = global.arena;

    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();

    var it = init.args.iterateAllocator(arena) catch oom.fail();
    _ = it.skip();
    var ir_dir: ?[]const u8 = null;
    var out_dir: ?[]const u8 = null;
    var api_report: ?[]const u8 = null;
    var generation_report: ?[]const u8 = null;
    var abi_manifest: ?[]const u8 = null;
    var find_name: ?[]const u8 = null;
    while (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--ir")) {
            ir_dir = it.next() orelse usage();
        } else if (std.mem.eql(u8, arg, "--out")) {
            out_dir = it.next() orelse usage();
        } else if (std.mem.eql(u8, arg, "--api-report")) {
            api_report = it.next() orelse usage();
        } else if (std.mem.eql(u8, arg, "--generation-report")) {
            generation_report = it.next() orelse usage();
        } else if (std.mem.eql(u8, arg, "--abi-manifest")) {
            abi_manifest = it.next() orelse usage();
        } else if (std.mem.eql(u8, arg, "--find")) {
            find_name = it.next() orelse usage();
        } else {
            std.debug.print("win32zig: unexpected argument '{s}'\n", .{arg});
            usage();
        }
    }
    if (ir_dir == null) {
        std.debug.print("win32zig: --ir is required\n", .{});
        usage();
    }
    if (find_name == null and out_dir == null) {
        std.debug.print("win32zig: --out is required unless --find is used\n", .{});
        usage();
    }

    const bundle = ir.Bundle.load(arena, io, ir_dir.?) catch |err| {
        switch (err) {
            error.OutOfMemory => oom.fail(),
            error.InvalidIr => {
                std.debug.print("win32zig: failed to load IR: {s}\n", .{@errorName(err)});
                std.process.exit(1);
            },
        }
    };
    const attrs = try bundle.buildAttrs();
    var db = try lower.Db.build(arena, &bundle, attrs);
    try db.diag.appendSlice(arena, "");

    if (find_name) |fname| {
        for (0..db.short.len) |i_u| {
            const i: u32 = @intCast(i_u);
            if (std.mem.indexOf(u8, db.short[i], fname) == null) continue;
            std.debug.print("TypeDef {d}: ns={s} full={s} kind={t} parent={?d} top={d} arch={d} emit_name={s}\n", .{ i, db.ns[i], db.full[i], db.kind[i], db.parent[i], db.top[i], db.arch[i], db.emit_name[i] });
            for (db.attrs.attrsFor(@intFromEnum(ir.Table.TypeDef), i)) |*a| std.debug.print("   attr {s} fixed={d} named={d}\n", .{ a.simple, a.fixed.len, a.named.len });
            std.debug.print("   fields={d} children={d}\n", .{ db.fieldsOf(i).limit - db.fieldsOf(i).start, db.children[i].len });
        }
        return;
    }

    const opts: emit.Options = .{
        .out_dir = out_dir.?,
        .api_report = api_report,
        .generation_report = generation_report,
        .abi_manifest = abi_manifest,
    };
    const stats = emit.generate(arena, io, &db, opts) catch |err| {
        // The failure kinds are distinct so a caller can tell an unusable IR
        // file from a generation that ran but could not project a type, and
        // from an I/O problem on the output directory.
        switch (err) {
            error.UnresolvedNamedType => {
                std.debug.print("win32zig: generation failed: {d} named type(s) could not be projected\n", .{db.failures});
                if (db.diag.items.len > 0) std.debug.print("{s}", .{db.diag.items});
                std.process.exit(2);
            },
            error.OutOfMemory => oom.fail(),
            error.InvalidDestination => {
                std.debug.print("win32zig: generation failed: '{s}' is not a usable output directory\n", .{out_dir.?});
                std.process.exit(3);
            },
            else => {
                std.debug.print("win32zig: generation failed: {s}\n", .{@errorName(err)});
                if (db.diag.items.len > 0) std.debug.print("{s}", .{db.diag.items});
                std.process.exit(3);
            },
        }
    };

    std.debug.print(
        "win32zig: generated {s} from IR ({d} assembly(s), {d} records)\n" ++
            "  namespaces      = {d}\n" ++
            "  enums           = {d}\n" ++
            "  records         = {d}\n" ++
            "  coms            = {d}\n" ++
            "  delegates       = {d}\n" ++
            "  handles         = {d}\n" ++
            "  aliases         = {d}\n" ++
            "  functions       = {d}\n" ++
            "  constants       = {d}\n" ++
            "  arch_variants   = {d}\n" ++
            "  collisions      = {d}\n" ++
            "  warnings        = {d}\n" ++
            "  attr_decode_failures = {d}\n" ++
            "  unresolved_named_types = {d}\n",
        .{
            out_dir.?,
            bundle.assemblies.len,
            bundle.records.len,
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
            db.failures,
        },
    );
    if (db.diag.items.len > 0) std.debug.print("{s}", .{db.diag.items});
}
