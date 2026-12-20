// SPDX-License-Identifier: ISC
const std = @import("std");
const oom = @import("oom.zig");
const ir = @import("ir.zig");
const naming = @import("naming.zig");
const overrides = @import("overrides.zig");
const lower = @import("lower.zig");

pub const Renderer = struct {
    db: *lower.Db,
    arena: std.mem.Allocator,
    cur_ns: []const u8,
    cur_top: u32,
    imports: std.StringHashMapUnmanaged(void) = .{},
    uses_runtime: bool = false,
    avoid: ?*const std.StringHashMapUnmanaged(void) = null,

    pub fn init(db: *lower.Db, arena: std.mem.Allocator, cur_ns: []const u8, cur_top: u32) Renderer {
        return .{ .db = db, .arena = arena, .cur_ns = cur_ns, .cur_top = cur_top };
    }

    pub fn render(self: *Renderer, t: *const ir.Type, is_const: bool, bare: bool) []const u8 {
        return switch (t.*) {
            .modified => |m| blk: {
                const named = ir.namedOf(m.modifier);
                const const_modifier = if (named) |n| self.db.bundle.isConstModifier(n.handle) else false;
                break :blk self.render(m.unmodified, is_const or const_modifier, bare);
            },
            .primitive => |p| primText(p.code),
            .typedef, .typeref, .typespec => {
                const n = self.db.bundle.nameOfType(t);
                return self.renderNamed(n.ns, n.name, is_const, bare);
            },
            .pointer => |child| blk: {
                const u = ir.unwrapConst(child, self.db.bundle);
                const pointee_const = is_const or u.const_;
                const inner_void = ir.unwrapConst(u.inner, self.db.bundle);
                if (ir.typePrim(inner_void.inner)) |p| {
                    if (p == .void_) {
                        // Legacy projection renders every pointer-to-void as an
                        // opaque pointer, ignoring the metadata const modifier.
                        if (bare) break :blk "*anyopaque";
                        break :blk "?*anyopaque";
                    }
                }
                // A pointer to a COM interface is a pointer to an optional
                // interface pointer (`?*?*Iface`), not a pointer to the union
                // value. Render the pointee non-bare so its own `?*` survives.
                const pointee_is_com: bool = if (ir.namedOf(ir.unwrapModified(u.inner))) |n| b: {
                    const name = self.db.bundle.nameOfHandle(n.handle);
                    break :b self.db.isCom(name.ns, name.name);
                } else false;
                const inner_text = self.render(u.inner, false, if (pointee_is_com) false else true);
                const prefix: []const u8 = if (bare) "*" else "?*";
                if (pointee_const) break :blk std.fmt.allocPrint(self.arena, "{s}const {s}", .{ prefix, inner_text }) catch oom.fail();
                break :blk std.fmt.allocPrint(self.arena, "{s}{s}", .{ prefix, inner_text }) catch oom.fail();
            },
            .byref => |child| blk: {
                const u = ir.unwrapConst(child, self.db.bundle);
                const inner_void = ir.unwrapConst(u.inner, self.db.bundle);
                if (ir.typePrim(inner_void.inner)) |p| {
                    if (p == .void_) {
                        if (bare) break :blk "*anyopaque";
                        break :blk "?*anyopaque";
                    }
                }
                const inner_text = self.render(u.inner, false, true);
                const prefix: []const u8 = if (bare) "*" else "?*";
                if (is_const or u.const_) break :blk std.fmt.allocPrint(self.arena, "{s}const {s}", .{ prefix, inner_text }) catch oom.fail();
                break :blk std.fmt.allocPrint(self.arena, "{s}{s}", .{ prefix, inner_text }) catch oom.fail();
            },
            .szarray => |child| blk: {
                const u = ir.unwrapConst(child, self.db.bundle);
                const inner_text = self.render(u.inner, false, true);
                break :blk std.fmt.allocPrint(self.arena, "{s}[*]{s}", .{ if (bare) "*" else "?*", inner_text }) catch oom.fail();
            },
            .pinned => |child| self.render(child, is_const, bare),
            .array => |a| blk: {
                const u = ir.unwrapConst(a.element, self.db.bundle);
                const inner_text = self.render(u.inner, false, true);
                const n: u32 = if (a.rank == 1 and a.sizes.len >= 1) a.sizes[0] else 1;
                break :blk std.fmt.allocPrint(self.arena, "[{d}]{s}", .{ n, inner_text }) catch oom.fail();
            },
            .genericInst => |g| self.render(g.generic, is_const, bare),
            .genericTypeParam, .genericMethodParam => "anytype",
            .serializedType => |n| self.unresolved("<serialized>", n, bare),
            .systemType => self.unresolved("<system-type>", "System.Type", bare),
            .functionPointer => |m| blk: {
                const text = self.renderFnPtr(&m);
                break :blk if (bare) text else std.fmt.allocPrint(self.arena, "?{s}", .{text}) catch oom.fail();
            },
        };
    }

    pub fn renderFnPtr(self: *Renderer, m: *const ir.MethodSig) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        out.appendSlice(self.arena, "*const fn(") catch oom.fail();
        for (m.parameter_types, 0..) |p, i| {
            if (i > 0) out.appendSlice(self.arena, ", ") catch oom.fail();
            out.appendSlice(self.arena, self.render(p, false, false)) catch oom.fail();
        }
        if (m.vararg()) {
            if (m.parameter_types.len > 0) out.appendSlice(self.arena, ", ...") catch oom.fail() else out.appendSlice(self.arena, "...") catch oom.fail();
        }
        const cc = overrides.callconvFromMethodSig(m);
        out.print(self.arena, ") callconv({s}) ", .{cc}) catch oom.fail();
        out.appendSlice(self.arena, self.render(m.return_type, false, false)) catch oom.fail();
        out.appendSlice(self.arena, ";") catch oom.fail();
        return out.items;
    }

    /// Render a bare reference to a named type (no leading optional marker).
    pub fn namedRef(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        return self.renderNamed(ns, name, false, true);
    }

    fn renderNamed(self: *Renderer, ns: []const u8, name: []const u8, is_const: bool, bare: bool) []const u8 {
        if (overrides.externalProjection(ns, name)) return "*anyopaque";
        if (overrides.redirect(ns, name)) |r| {
            switch (r.kind) {
                .string_u8 => return self.stringType("u8", is_const, bare),
                .string_u16 => return self.stringType("u16", is_const, bare),
                .native => {
                    if (std.mem.startsWith(u8, r.text, "zig.")) self.uses_runtime = true;
                    if (r.optional) {
                        if (bare) return r.text;
                        return std.fmt.allocPrint(self.arena, "?{s}", .{r.text}) catch oom.fail();
                    }
                    return r.text;
                },
            }
        }
        if (name.len == 0) return self.unresolved(ns, "<unnamed>", bare);
        const qual = self.qualify(ns, name);
        if (self.db.isPointerLike(ns, name)) {
            if (bare) return qual;
            if (self.db.isCom(ns, name)) {
                return std.fmt.allocPrint(self.arena, "?*{s}", .{qual}) catch oom.fail();
            }
            return std.fmt.allocPrint(self.arena, "?{s}", .{qual}) catch oom.fail();
        }
        return qual;
    }

    fn stringType(self: *Renderer, elem: []const u8, is_const: bool, bare: bool) []const u8 {
        const opt: []const u8 = if (bare) "" else "?";
        if (is_const) return std.fmt.allocPrint(self.arena, "{s}[*:0]const {s}", .{ opt, elem }) catch oom.fail();
        return std.fmt.allocPrint(self.arena, "{s}[*:0]{s}", .{ opt, elem }) catch oom.fail();
    }

    fn unresolved(self: *Renderer, ns: []const u8, name: []const u8, bare: bool) []const u8 {
        self.db.failures += 1;
        if (self.db.failures <= 50) {
            self.db.diag.print(self.arena, "error: unresolved named type {s}::{s} from {s}; no emitted declaration or explicit projection\n", .{ ns, name, self.cur_ns }) catch {};
        }
        // Generation is rejected when failures is nonzero. Keep any temporary
        // diagnostic artifact pointer-shaped rather than inventing a value ABI.
        return if (bare) "*anyopaque" else "?*anyopaque";
    }

    fn qualify(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        if (std.mem.eql(u8, ns, self.cur_ns)) {
            if (std.mem.indexOfScalar(u8, name, '.') != null) return self.resolveNestedPath(ns, name);
            return overrides.typeRename(name);
        }
        if (self.db.ns_map.get(ns) == null) return self.unresolved(ns, name, true);
        self.imports.put(self.arena, ns, {}) catch oom.fail();
        const alias = naming.namespacePath(self.arena, ns).alias;
        return std.fmt.allocPrint(self.arena, "{s}.{s}", .{ alias, overrides.typeRename(name) }) catch oom.fail();
    }

    fn resolveNestedPath(self: *Renderer, ns: []const u8, name: []const u8) []const u8 {
        const arena = self.arena;
        var it = std.mem.splitScalar(u8, name, '.');
        const first = it.next() orelse return name;
        const cands = self.db.lookup(ns, first);
        if (cands.len == 0) return self.unresolved(ns, name, true);
        var segments: std.ArrayList([]const u8) = .empty;
        while (it.next()) |seg| segments.append(arena, seg) catch oom.fail();

        var fallback: ?[]const u8 = null;
        for (cands) |c| {
            const path = self.walkNested(c, segments.items) orelse continue;
            if (self.db.top[c] == self.cur_top) return path;
            if (fallback == null) fallback = path;
        }
        return fallback orelse self.unresolved(ns, name, true);
    }

    fn walkNested(self: *Renderer, base: u32, segments: []const []const u8) ?[]const u8 {
        const arena = self.arena;
        const same_top = self.db.top[base] == self.cur_top;
        var out: std.ArrayList(u8) = .empty;
        if (!same_top) out.appendSlice(arena, self.db.emit_name[base]) catch oom.fail();
        var cur = base;
        for (segments) |seg| {
            var next: ?u32 = null;
            for (self.db.children[cur]) |kid| {
                if (std.mem.eql(u8, self.db.short[kid], seg) or std.mem.eql(u8, self.db.emit_name[kid], seg)) {
                    next = kid;
                    break;
                }
            }
            cur = next orelse return null;
            if (out.items.len > 0) out.append(arena, '.') catch oom.fail();
            out.appendSlice(arena, self.db.emit_name[cur]) catch oom.fail();
        }
        if (out.items.len == 0) return null;
        return out.items;
    }
};

pub fn primText(code: u8) []const u8 {
    const p = std.enums.fromInt(ir.Prim, code) orelse return "anyopaque";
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
        .object, .typedref => "?*anyopaque",
    };
}
