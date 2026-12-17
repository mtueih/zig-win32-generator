// SPDX-License-Identifier: ISC
const std = @import("std");
const md = @import("md.zig");
const sig = @import("sig.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");
const lower = @import("lower.zig");

pub const Renderer = struct {
    db: *lower.Db,
    arena: std.mem.Allocator,
    cur_ns: []const u8,
    cur_top: u32,
    /// namespaces referenced from this file (full namespace name)
    imports: std.StringHashMapUnmanaged(void) = .{},
    uses_runtime: bool = false,
    errors: u32 = 0,
    /// Names visible at the namespace level (must not be shadowed by generated parameter names).
    avoid: ?*const std.StringHashMapUnmanaged(void) = null,

    pub fn init(db: *lower.Db, arena: std.mem.Allocator, cur_ns: []const u8, cur_top: u32) Renderer {
        return .{ .db = db, .arena = arena, .cur_ns = cur_ns, .cur_top = cur_top };
    }

    pub fn render(self: *Renderer, t: *const sig.Type, is_const: bool, bare: bool) []const u8 {
        switch (t.*) {
            .cmod => |c| return self.render(c.child, is_const or c.const_, bare),
            .prim => |p| return primText(p),
            .named => |n| return self.renderNamed(n, is_const, bare),
            .ptr => {
                const u = sig.unwrapConst(t.ptr);
                const pointee_const = is_const or u.const_;
                const child = sig.unwrapConst(u.inner);
                if (child.inner.* == .prim and child.inner.prim == .void_) {
                    return if (bare) "*anyopaque" else "?*anyopaque";
                }
                const inner_text = self.render(child.inner, false, true);
                const prefix = if (bare) "*" else "?*";
                if (pointee_const) return std.fmt.allocPrint(self.arena, "{s}const {s}", .{ prefix, inner_text }) catch @panic("oom");
                return std.fmt.allocPrint(self.arena, "{s}{s}", .{ prefix, inner_text }) catch @panic("oom");
            },
            .byref => {
                const child = sig.unwrapConst(t.byref);
                const inner_text = self.render(child.inner, false, true);
                if (child.const_ or is_const) return std.fmt.allocPrint(self.arena, "{s}const {s}", .{ if (bare) "*" else "?*", inner_text }) catch @panic("oom");
                return std.fmt.allocPrint(self.arena, "{s}{s}", .{ if (bare) "*" else "?*", inner_text }) catch @panic("oom");
            },
            .szarray => {
                const child = sig.unwrapConst(t.szarray);
                const inner_text = self.render(child.inner, false, true);
                return std.fmt.allocPrint(self.arena, "{s}[*]{s}", .{ if (bare) "*" else "?*", inner_text }) catch @panic("oom");
            },
            .array => |a| {
                const child = sig.unwrapConst(a.child);
                const inner_text = self.render(child.inner, false, true);
                const n: u32 = if (a.rank == 1 and a.sizes.len >= 1) a.sizes[0] else 1;
                return std.fmt.allocPrint(self.arena, "[{d}]{s}", .{ n, inner_text }) catch @panic("oom");
            },
            .fnptr => |m| {
                const text = self.renderFnPtr(&m);
                return if (bare) text else std.fmt.allocPrint(self.arena, "?{s}", .{text}) catch @panic("oom");
            },
        }
    }

    pub fn renderFnPtr(self: *Renderer, m: *const sig.MethodSig) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        out.appendSlice(self.arena, "*const fn(") catch @panic("oom");
        for (m.params, 0..) |p, i| {
            if (i > 0) out.appendSlice(self.arena, ", ") catch @panic("oom");
            out.appendSlice(self.arena, self.render(p, false, false)) catch @panic("oom");
        }
        if (m.vararg) {
            if (m.params.len > 0) out.appendSlice(self.arena, ", ...") catch @panic("oom") else out.appendSlice(self.arena, "...") catch @panic("oom");
        }
        const cc: []const u8 = if (m.vararg) ".c" else ".winapi";
        out.print(self.arena, ") callconv({s}) ", .{cc}) catch @panic("oom");
        out.appendSlice(self.arena, self.render(m.ret, false, false)) catch @panic("oom");
        out.appendSlice(self.arena, ";") catch @panic("oom");
        return out.items;
    }

    /// Render a bare reference to a named type (no leading optional marker).
    pub fn namedRef(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        return self.renderNamed(.{ .ns = ns, .name = name, .kind = .typedef }, false, true);
    }

    fn renderNamed(self: *Renderer, n: sig.Named, is_const: bool, bare: bool) []const u8 {
        if (overrides.redirect(n.ns, n.name)) |r| {
            switch (r.kind) {
                .string_u8 => return self.stringType("u8", is_const, bare),
                .string_u16 => return self.stringType("u16", is_const, bare),
                .native => {
                    if (std.mem.startsWith(u8, r.text, "zig.")) self.uses_runtime = true;
                    if (r.optional) {
                        if (bare) return r.text;
                        return std.fmt.allocPrint(self.arena, "?{s}", .{r.text}) catch @panic("oom");
                    }
                    return r.text;
                },
            }
        }
        const qual = self.qualify(n.ns, n.name);
        if (self.db.isPointerLike(n.ns, n.name)) {
            if (bare) return qual;
            return std.fmt.allocPrint(self.arena, "?{s}", .{qual}) catch @panic("oom");
        }
        return qual;
    }

    fn stringType(self: *Renderer, elem: []const u8, is_const: bool, bare: bool) []const u8 {
        const opt: []const u8 = if (bare) "" else "?";
        void_(self);
        if (is_const) return std.fmt.allocPrint(self.arena, "{s}[*:0]const {s}", .{ opt, elem }) catch @panic("oom");
        return std.fmt.allocPrint(self.arena, "{s}[*:0]{s}", .{ opt, elem }) catch @panic("oom");
    }

    fn qualify(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        if (std.mem.eql(u8, ns, self.cur_ns)) {
            if (std.mem.indexOfScalar(u8, name, '.') != null) {
                return self.resolveNestedPath(ns, name);
            }
            return overrides.typeRename(name);
        }
        if (self.db.ns_map.get(ns) == null) {
            // Referenced namespace comes from an assembly outside this run (e.g. the separate
            // Microsoft.Direct3D.D3D12.winmd); v1 does not merge it. Keep the referencing file
            // compilable with an opaque pointer placeholder.
            self.errors += 1;
            if (self.errors <= 30) {
                self.db.diag.print(self.arena, "error: reference to non-emitted namespace {s}::{s} from {s}\n", .{ ns, name, self.cur_ns }) catch {};
            }
            return "*anyopaque";
        }
        self.imports.put(self.arena, ns, {}) catch @panic("oom");
        const alias = naming.namespacePath(self.arena, ns).alias;
        return std.fmt.allocPrint(self.arena, "{s}.{s}", .{ alias, overrides.typeRename(name) }) catch @panic("oom");
    }

    /// Resolve a dotted nested type reference such as
    /// "WSABUF._Anonymous_e__Struct._Anonymous_e__Union" to the (possibly renamed) emitted path.
    fn resolveNestedPath(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        const arena = self.arena;
        var it = std.mem.splitScalar(u8, name, '.');
        const first = it.next() orelse return name;
        const cands = self.db.lookup(ns, first);
        if (cands.len == 0) return name;
        var base: u32 = cands[0];
        for (cands) |c| {
            if (self.db.top[c] == self.cur_top) {
                base = c;
                break;
            }
        }
        const same_top = self.db.top[base] == self.cur_top;
        var out: std.ArrayList(u8) = .empty;
        if (!same_top) out.appendSlice(arena, self.db.emit_name[base]) catch @panic("oom");
        var cur = base;
        while (it.next()) |seg| {
            var next: ?u32 = null;
            for (self.db.children[cur]) |kid| {
                if (std.mem.eql(u8, self.db.short[kid], seg) or std.mem.eql(u8, self.db.emit_name[kid], seg)) {
                    next = kid;
                    break;
                }
            }
            cur = next orelse return name;
            if (out.items.len > 0) out.append(arena, '.') catch @panic("oom");
            out.appendSlice(arena, self.db.emit_name[cur]) catch @panic("oom");
        }
        if (out.items.len == 0) return name;
        return out.items;
    }
};

fn void_(_: *Renderer) void {}

pub fn primText(p: sig.Prim) []const u8 {
    return switch (p) {
        .void_ => "void",
        .boolean => "bool",
        .char => "u16",
        .i1 => "i8",
        .u1 => "u8",
        .i2 => "i16",
        .u2 => "u16",
        .i4 => "i32",
        .u4 => "u32",
        .i8 => "i64",
        .u8 => "u64",
        .r4 => "f32",
        .r8 => "f64",
        .intptr => "isize",
        .uintptr => "usize",
        .string => "?[*:0]const u16",
        .object => "?*anyopaque",
        .typedref => "?*anyopaque",
    };
}
