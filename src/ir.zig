// SPDX-License-Identifier: ISC
//! Strict loader and in-memory model for the WinMD IR emitted by WinmdExporter.
//!
//! The IR is the only metadata input to the generator. Every JSON object is
//! validated while loading: missing fields, wrong types, unknown fields,
//! unknown tags, duplicate RIDs, invalid handles and row-count mismatches are
//! fatal. All parsed storage belongs to the caller-provided arena.

const std = @import("std");

/// The failures the IR loader can report.
///
/// `InvalidIr` means the input is not a valid IR directory. `OutOfMemory`
/// means the loader could not allocate. The two are separate because a
/// caller that only sees "invalid IR" cannot tell a corrupt file from a
/// machine that ran out of memory, and the two need different responses: a
/// corrupt file is the input's fault, a full disk is not.
pub const LoadError = error{ InvalidIr, OutOfMemory };

/// The deepest nesting the IR parsers accept.
///
/// The type and method-signature parsers have always had a limit; a value
/// node can nest just as deeply, because `enum`, `boxed` and `array` values
/// all contain another value. Without a limit a corrupt or hostile IR file
/// makes the generator exhaust the stack instead of reporting a bad input.
/// The limit is far above anything real metadata produces.
pub const max_nesting_depth: u32 = 128;

fn fail(comptime fmt: []const u8, args: anytype) LoadError {
    std.debug.print("win32zig: invalid IR: " ++ fmt ++ "\n", args);
    return error.InvalidIr;
}

fn failAt(where: []const u8, comptime fmt: []const u8, args: anytype) LoadError {
    return fail("{s}: " ++ fmt, .{where} ++ args);
}

const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

// ---------------------------------------------------------------------------
// ECMA-335 table ids used by the IR.
// ---------------------------------------------------------------------------

pub const Table = enum(u8) {
    Module = 0,
    TypeRef = 1,
    TypeDef = 2,
    Field = 4,
    MethodDef = 6,
    Param = 8,
    InterfaceImpl = 9,
    MemberRef = 10,
    Constant = 11,
    CustomAttribute = 12,
    FieldMarshal = 13,
    DeclSecurity = 14,
    ClassLayout = 15,
    FieldLayout = 16,
    StandAloneSig = 17,
    EventMap = 18,
    Event = 20,
    PropertyMap = 21,
    Property = 23,
    MethodSemantics = 24,
    MethodImpl = 25,
    ModuleRef = 26,
    TypeSpec = 27,
    ImplMap = 28,
    FieldRva = 29,
    Assembly = 32,
    AssemblyRef = 35,
    AssemblyFile = 38,
    ExportedType = 39,
    ManifestResource = 40,
    NestedClass = 41,
    GenericParam = 42,
    MethodSpec = 43,
    GenericParamConstraint = 44,

    pub fn fromName(name: []const u8) ?Table {
        const entries = [_]struct { name: []const u8, table: Table }{
            .{ .name = "Module", .table = .Module },
            .{ .name = "TypeRef", .table = .TypeRef },
            .{ .name = "TypeDef", .table = .TypeDef },
            .{ .name = "Field", .table = .Field },
            .{ .name = "MethodDef", .table = .MethodDef },
            .{ .name = "Param", .table = .Param },
            .{ .name = "InterfaceImpl", .table = .InterfaceImpl },
            .{ .name = "MemberRef", .table = .MemberRef },
            .{ .name = "Constant", .table = .Constant },
            .{ .name = "CustomAttribute", .table = .CustomAttribute },
            .{ .name = "FieldMarshal", .table = .FieldMarshal },
            .{ .name = "DeclSecurity", .table = .DeclSecurity },
            .{ .name = "ClassLayout", .table = .ClassLayout },
            .{ .name = "FieldLayout", .table = .FieldLayout },
            .{ .name = "StandAloneSig", .table = .StandAloneSig },
            .{ .name = "EventMap", .table = .EventMap },
            .{ .name = "Event", .table = .Event },
            .{ .name = "PropertyMap", .table = .PropertyMap },
            .{ .name = "Property", .table = .Property },
            .{ .name = "MethodSemantics", .table = .MethodSemantics },
            .{ .name = "MethodImpl", .table = .MethodImpl },
            .{ .name = "ModuleRef", .table = .ModuleRef },
            .{ .name = "TypeSpec", .table = .TypeSpec },
            .{ .name = "ImplMap", .table = .ImplMap },
            .{ .name = "FieldRva", .table = .FieldRva },
            .{ .name = "FieldRVA", .table = .FieldRva },
            .{ .name = "Assembly", .table = .Assembly },
            .{ .name = "AssemblyRef", .table = .AssemblyRef },
            .{ .name = "File", .table = .AssemblyFile },
            .{ .name = "AssemblyFile", .table = .AssemblyFile },
            .{ .name = "ExportedType", .table = .ExportedType },
            .{ .name = "ManifestResource", .table = .ManifestResource },
            .{ .name = "NestedClass", .table = .NestedClass },
            .{ .name = "GenericParam", .table = .GenericParam },
            .{ .name = "MethodSpec", .table = .MethodSpec },
            .{ .name = "GenericParamConstraint", .table = .GenericParamConstraint },
        };
        for (entries) |e| if (std.mem.eql(u8, e.name, name)) return e.table;
        return null;
    }
};

pub const max_table: usize = 45;

pub const Kind = enum {
    Module,
    Assembly,
    AssemblyRef,
    AssemblyFile,
    ExportedType,
    ManifestResource,
    TypeRef,
    TypeDef,
    TypeSpec,
    Field,
    MethodDef,
    Param,
    InterfaceImpl,
    MemberRef,
    Constant,
    CustomAttribute,
    FieldMarshal,
    DeclSecurity,
    ClassLayout,
    FieldLayout,
    FieldRva,
    EventMap,
    Event,
    PropertyMap,
    Property,
    MethodSemantics,
    MethodImpl,
    ModuleRef,
    ImplMap,
    NestedClass,
    GenericParam,
    MethodSpec,
    GenericParamConstraint,
    StandAloneSig,

    pub fn fromName(name: []const u8) ?Kind {
        inline for (std.meta.tags(Kind)) |k| {
            if (std.mem.eql(u8, name, @tagName(k))) return k;
        }
        if (std.mem.eql(u8, name, "File")) return .AssemblyFile;
        return null;
    }

    pub fn table(self: Kind) Table {
        return switch (self) {
            .Module => .Module,
            .Assembly => .Assembly,
            .AssemblyRef => .AssemblyRef,
            .AssemblyFile => .AssemblyFile,
            .ExportedType => .ExportedType,
            .ManifestResource => .ManifestResource,
            .TypeRef => .TypeRef,
            .TypeDef => .TypeDef,
            .TypeSpec => .TypeSpec,
            .Field => .Field,
            .MethodDef => .MethodDef,
            .Param => .Param,
            .InterfaceImpl => .InterfaceImpl,
            .MemberRef => .MemberRef,
            .Constant => .Constant,
            .CustomAttribute => .CustomAttribute,
            .FieldMarshal => .FieldMarshal,
            .DeclSecurity => .DeclSecurity,
            .ClassLayout => .ClassLayout,
            .FieldLayout => .FieldLayout,
            .FieldRva => .FieldRva,
            .EventMap => .EventMap,
            .Event => .Event,
            .PropertyMap => .PropertyMap,
            .Property => .Property,
            .MethodSemantics => .MethodSemantics,
            .MethodImpl => .MethodImpl,
            .ModuleRef => .ModuleRef,
            .ImplMap => .ImplMap,
            .NestedClass => .NestedClass,
            .GenericParam => .GenericParam,
            .MethodSpec => .MethodSpec,
            .GenericParamConstraint => .GenericParamConstraint,
            .StandAloneSig => .StandAloneSig,
        };
    }
};

// ---------------------------------------------------------------------------
// Handles, names and decoded type nodes.
// ---------------------------------------------------------------------------

pub const Handle = struct {
    table: u8,
    rid: u32,
    /// Source assembly index from the manifest; handles are local to it.
    assembly: u32,

    pub fn isNull(self: Handle) bool {
        return self.rid == 0;
    }
};

pub const Name = struct {
    ns: []const u8 = "",
    name: []const u8 = "",

    pub fn eql(a: Name, b: Name) bool {
        return std.mem.eql(u8, a.ns, b.ns) and std.mem.eql(u8, a.name, b.name);
    }
    pub fn is(a: Name, ns: []const u8, name: []const u8) bool {
        return std.mem.eql(u8, a.ns, ns) and std.mem.eql(u8, a.name, name);
    }
};

pub const Prim = enum(u8) {
    void_ = 0x01,
    boolean = 0x02,
    char = 0x03,
    i1 = 0x04,
    u1 = 0x05,
    i2 = 0x06,
    u2 = 0x07,
    i4 = 0x08,
    u4 = 0x09,
    i8 = 0x0a,
    u8 = 0x0b,
    r4 = 0x0c,
    r8 = 0x0d,
    string = 0x0e,
    typedref = 0x16,
    intptr = 0x18,
    uintptr = 0x19,
    object = 0x1c,
};

pub const Named = struct {
    handle: Handle,
    raw_type_kind: []const u8 = "",
};

pub const ArrayInfo = struct {
    element: *Type,
    rank: u32,
    sizes: []u32,
    lower_bounds: []i64,
};

pub const Modified = struct {
    required: bool,
    modifier: *Type,
    unmodified: *Type,
};

pub const MethodSig = struct {
    header: u8,
    calling_convention: u8,
    calling_convention_name: []const u8,
    attributes: u32,
    generic: bool,
    instance: bool,
    explicit_this: bool,
    generic_parameter_count: u32,
    required_parameter_count: u32,
    return_type: *Type,
    parameter_types: []*Type,

    pub fn vararg(self: MethodSig) bool {
        return self.calling_convention == 0x05;
    }
};

pub const TypeTag = enum {
    primitive,
    typedef,
    typeref,
    typespec,
    modified,
    pointer,
    byref,
    szarray,
    pinned,
    array,
    genericInst,
    genericTypeParam,
    genericMethodParam,
    functionPointer,
    serializedType,
    systemType,
};

pub const Type = union(TypeTag) {
    primitive: struct { code: u8, name: []const u8 },
    typedef: Named,
    typeref: Named,
    typespec: Named,
    modified: Modified,
    pointer: *Type,
    byref: *Type,
    szarray: *Type,
    pinned: *Type,
    array: ArrayInfo,
    genericInst: struct { generic: *Type, arguments: []*Type },
    genericTypeParam: u32,
    genericMethodParam: u32,
    functionPointer: MethodSig,
    serializedType: []const u8,
    /// A custom-attribute System.Type slot. Its value is a separate `type` CAValue;
    /// this node describes the slot, not a metadata TypeDef/TypeRef identity.
    systemType,
};

pub fn prim(p: Prim) Type {
    return .{ .primitive = .{ .code = @intFromEnum(p), .name = @tagName(p) } };
}

pub fn typePrim(t: *const Type) ?Prim {
    return switch (t.*) {
        .primitive => |p| std.enums.fromInt(Prim, p.code),
        else => null,
    };
}

pub fn namedOf(t: *const Type) ?Named {
    return switch (t.*) {
        .typedef => |n| n,
        .typeref => |n| n,
        .typespec => |n| n,
        else => null,
    };
}

pub fn unwrapModified(t: *const Type) *const Type {
    var p = t;
    while (p.* == .modified) p = p.modified.unmodified;
    return p;
}

/// Strip every `modified` wrapper and report whether one of them was the
/// compiler const modifier.
///
/// The modifier test needs the loaded bundle, so it cannot be a free function
/// anymore: the bundle used to be reachable through a process-wide variable,
/// which made the loader single-shot and impossible to use twice in one
/// process. The bundle now passes itself.
pub fn unwrapConst(t: *const Type, bundle: *const Bundle) struct { inner: *const Type, const_: bool } {
    var p = t;
    var found = false;
    while (p.* == .modified) {
        const named = namedOf(p.modified.modifier) orelse break;
        if (bundle.isConstModifier(named.handle)) found = true;
        p = p.modified.unmodified;
    }
    return .{ .inner = p, .const_ = found };
}

/// The state the unchecked (post-validation) parsers need.
///
/// The strict loader validates every IR node before the unchecked parsers see
/// it. Those parsers therefore only need an allocator and the IR format
/// version; they must not reach for process-wide state, because the loader has
/// to be usable more than once per process (tests, future parallel loads,
/// embedding the generator in a long-lived service).
pub const ParseCtx = struct {
    arena: std.mem.Allocator,
    format_version: u32,
};

// ---------------------------------------------------------------------------
// Custom-attribute / constant values.
// ---------------------------------------------------------------------------

pub const ValueTag = enum {
    boolean,
    char,
    int,
    float,
    string,
    value,
    null,
    enum_,
    type,
    array,
    boxed,
};

pub const IntValue = struct {
    type_code: u8,
    signed: bool,
    width: u32,
    bits: u128,
};

pub const FloatValue = struct {
    type_code: u8,
    width: u32,
    bits: u128,
};

pub const EnumValue = struct {
    type_node: *Type,
    underlying: Prim,
    value: *ValueNode,
};

pub const ValueNode = struct {
    tag: ValueTag,
    boolean: bool = false,
    char_code: u16 = 0,
    int: IntValue = .{ .type_code = 0, .signed = false, .width = 0, .bits = 0 },
    float: FloatValue = .{ .type_code = 0, .width = 0, .bits = 0 },
    string: ?[]const u8 = null,
    boxed: ?Value = null,
    enum_: ?EnumValue = null,
    type_name: []const u8 = "",
    items: []*ValueNode = &.{},
    boxed_type: ?*Type = null,
    boxed_value: ?*ValueNode = null,
};

pub const AttrValue = union(enum) {
    int: i64,
    uint: u64,
    string: ?[]const u8,
    bool_: bool,

    pub fn asUint(self: AttrValue) u64 {
        return switch (self) {
            .uint => |v| v,
            .int => |v| @bitCast(v),
            .bool_ => |v| @intFromBool(v),
            else => 0,
        };
    }
    pub fn asInt(self: AttrValue) i64 {
        return switch (self) {
            .int => |v| v,
            // A uint attribute above `maxInt(i64)` has no signed
            // representation. Truncating keeps the generator alive and
            // preserves the low bits, which is what the value means as a
            // bit pattern; an unchecked cast would panic in a safe build.
            .uint => |v| @bitCast(v),
            .bool_ => |v| @intFromBool(v),
            else => 0,
        };
    }
};

pub const NamedArg = struct { name: []const u8, value: AttrValue };

pub const Attr = struct {
    ns: []const u8,
    simple: []const u8,
    fixed: []const AttrValue,
    named: []const NamedArg,
};

pub const AttrMap = struct {
    map: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(Attr)) = .{},
    failed: u32 = 0,
    total: u32 = 0,

    pub fn attrsFor(self: *const AttrMap, table: u8, index: u32) []const Attr {
        const key = parentKey(table, index);
        if (self.map.get(key)) |list| return list.items;
        return &.{};
    }
    pub fn has(self: *const AttrMap, table: u8, index: u32, simple: []const u8) bool {
        for (self.attrsFor(table, index)) |*a| if (std.mem.eql(u8, a.simple, simple)) return true;
        return false;
    }
    pub fn find(self: *const AttrMap, table: u8, index: u32, simple: []const u8) ?*const Attr {
        for (self.attrsFor(table, index)) |*a| if (std.mem.eql(u8, a.simple, simple)) return a;
        return null;
    }
};

pub fn parentKey(table_raw: u32, index: u32) u64 {
    return (@as(u64, table_raw) << 32) | @as(u64, index);
}

/// Numeric value of a decoded Constant/CAValue integer node.
pub fn constUnsigned(v: *const ValueNode) u64 {
    return switch (v.tag) {
        .int => blk: {
            const width = v.int.width;
            const mask: u128 = if (width >= 64) std.math.maxInt(u64) else (@as(u128, 1) << @intCast(width)) - 1;
            break :blk @truncate(v.int.bits & mask);
        },
        .char => v.char_code,
        .boolean => @intFromBool(v.boolean),
        .enum_ => if (v.enum_) |e| constUnsigned(e.value) else 0,
        .boxed => if (v.boxed_value) |inner| constUnsigned(inner) else 0,
        .array => if (v.items.len > 0) constUnsigned(v.items[0]) else 0,
        .float => @truncate(v.float.bits),
        else => 0,
    };
}

fn orderKey(assembly: u32, table: u32, rid: u32) u64 {
    return (@as(u64, assembly) << 56) | (@as(u64, table) << 40) | @as(u64, rid);
}

// ---------------------------------------------------------------------------
// Validation primitives.
// ---------------------------------------------------------------------------

fn asObject(v: *const Value, where: []const u8) LoadError!*const ObjectMap {
    return switch (v.*) {
        .object => |*o| o,
        else => failAt(where, "expected object", .{}),
    };
}

fn asArray(v: *const Value, where: []const u8) LoadError![]const Value {
    return switch (v.*) {
        .array => |a| a.items,
        else => failAt(where, "expected array", .{}),
    };
}

fn field(obj: *const ObjectMap, key: []const u8, where: []const u8) LoadError!*const Value {
    return obj.getPtr(key) orelse failAt(where, "missing field '{s}'", .{key});
}

fn checkKeys(obj: *const ObjectMap, allowed: []const []const u8, where: []const u8) LoadError!void {
    var it = obj.iterator();
    while (it.next()) |entry| {
        var ok = false;
        for (allowed) |k| {
            if (std.mem.eql(u8, entry.key_ptr.*, k)) {
                ok = true;
                break;
            }
        }
        if (!ok) return failAt(where, "unknown field '{s}'", .{entry.key_ptr.*});
    }
}

fn requireKeys(obj: *const ObjectMap, required: []const []const u8, where: []const u8) LoadError!void {
    for (required) |k| _ = field(obj, k, where) catch |err| {
        if (err == error.InvalidIr) return failAt(where, "missing required field '{s}'", .{k});
        return err;
    };
}

fn str(v: *const Value, where: []const u8) LoadError![]const u8 {
    return switch (v.*) {
        .string => |s| s,
        else => failAt(where, "expected string", .{}),
    };
}

fn optStr(v: *const Value, where: []const u8) LoadError!?[]const u8 {
    return switch (v.*) {
        .null => null,
        .string => |s| s,
        else => failAt(where, "expected string or null", .{}),
    };
}

fn scalarText(v: *const Value, where: []const u8, arena: std.mem.Allocator) LoadError![]const u8 {
    return switch (v.*) {
        .string => |s| s,
        .integer => |i| std.fmt.allocPrint(arena, "{d}", .{i}) catch return error.OutOfMemory,
        .number_string => |s| s,
        else => failAt(where, "expected string or integer", .{}),
    };
}

fn readU64(v: *const Value, where: []const u8) LoadError!u64 {
    return switch (v.*) {
        .integer => |i| if (i >= 0) @intCast(i) else failAt(where, "expected non-negative integer", .{}),
        .number_string => |s| std.fmt.parseInt(u64, s, 10) catch failAt(where, "invalid integer '{s}'", .{s}),
        else => failAt(where, "expected integer", .{}),
    };
}

fn readI64(v: *const Value, where: []const u8) LoadError!i64 {
    return switch (v.*) {
        .integer => |i| i,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch failAt(where, "invalid integer '{s}'", .{s}),
        else => failAt(where, "expected integer", .{}),
    };
}

fn uintField(obj: *const ObjectMap, key: []const u8, where: []const u8) LoadError!u64 {
    const v = try field(obj, key, where);
    return readU64(v, where);
}

fn boolField(obj: *const ObjectMap, key: []const u8, where: []const u8) LoadError!bool {
    const v = try field(obj, key, where);
    return switch (v.*) {
        .bool => |b| b,
        else => failAt(where, "expected boolean field '{s}'", .{key}),
    };
}

fn u32Field(obj: *const ObjectMap, key: []const u8, where: []const u8) LoadError!u32 {
    const n = try uintField(obj, key, where);
    if (n > std.math.maxInt(u32)) return failAt(where, "field '{s}' exceeds u32", .{key});
    return @intCast(n);
}

fn parseHexBits(v: *const Value, where: []const u8) LoadError!u128 {
    const s: []const u8 = switch (v.*) {
        .string => |s| s,
        else => return failAt(where, "expected hex bit string", .{}),
    };
    if (std.mem.startsWith(u8, s, "0x") or std.mem.startsWith(u8, s, "0X")) {
        return std.fmt.parseInt(u128, s[2..], 16) catch failAt(where, "invalid hex bit string '{s}'", .{s});
    }
    return std.fmt.parseInt(u128, s, 16) catch failAt(where, "invalid hex bit string '{s}'", .{s});
}

// ---------------------------------------------------------------------------
// Manifest.
// ---------------------------------------------------------------------------

pub const TableInfo = struct {
    name: []const u8,
    table: u8,
    rows: u32,
    emitted: u32,
    rid_source: []const u8,
};

pub const Assembly = struct {
    source_index: u32,
    identity_key: []const u8,
    name: []const u8,
    version: []const u8,
    culture: ?[]const u8,
    public_key_token: ?[]const u8,
    public_key_hex: ?[]const u8,
    flags: u32,
    hash_algorithm: []const u8,
    path: []const u8,
    file_size: u64,
    sha256: []const u8,
    record_count: u32,
    module_name: []const u8 = "",
    module_generation: u16 = 0,
    module_mvid: []const u8 = "",
    tables: []TableInfo,
    counts: [max_table]u32 = std.mem.zeroes([max_table]u32),
};

const Manifest = struct {
    format_version: u32,
    schema_version: u32,
    records_file: []const u8,
    assemblies: []Assembly,
    total_records: u32,
};

const manifest_root_keys = [_][]const u8{ "format", "schemaVersion", "formatVersion", "recordsFile", "assemblies", "totals", "ignoredTables" };
const manifest_assembly_keys = [_][]const u8{
    "index", "identityKey", "name", "version", "culture", "publicKeyToken",
    "publicKeyHex", "flags", "hashAlgorithm", "path", "fileSize", "sha256",
    "module", "recordCount", "tables",
};
/// The keys the `module` object of a v2 manifest may carry.
///
/// The JSON Schema requires `name`, `generation`, `mvid`, `generationId` and
/// `baseGenerationId`, and rejects anything else. The loader has to accept
/// the same set, or the two halves of the contract disagree about what a
/// valid manifest is: a file the schema accepts could be rejected by the
/// loader, and a file the loader accepts could be rejected by the schema.
const manifest_module_keys = [_][]const u8{ "name", "generation", "mvid", "generationId", "baseGenerationId" };
const manifest_table_keys = [_][]const u8{ "name", "table", "rows", "emitted", "ridSource" };
const manifest_totals_keys = [_][]const u8{ "records", "byTable" };
const manifest_totals_table_keys = [_][]const u8{ "name", "table", "records" };

fn parseManifest(arena: std.mem.Allocator, bytes: []const u8) LoadError!Manifest {
    const parsed_value = std.json.parseFromSliceLeaky(Value, arena, bytes, .{ .allocate = .alloc_always, .parse_numbers = true }) catch {
        return fail("manifest.json is not valid JSON", .{});
    };
    const root = asObject(&parsed_value, "manifest") catch |err| return err;
    checkKeys(root, &manifest_root_keys, "manifest") catch |err| return err;
    requireKeys(root, &.{ "recordsFile", "assemblies", "totals" }, "manifest") catch |err| return err;

    const format = str(try field(root, "format", "manifest"), "manifest.format") catch |err| return err;
    if (!std.mem.eql(u8, format, "winmd-ir")) return fail("manifest.format must be 'winmd-ir'", .{});
    const has_schema = root.contains("schemaVersion");
    const has_format = root.contains("formatVersion");
    if (has_schema != has_format) return fail("schemaVersion and formatVersion must be present together", .{});
    var version: u32 = 1;
    if (has_schema) {
        version = u32Field(root, "schemaVersion", "manifest.schemaVersion") catch |err| return err;
        const format_version = u32Field(root, "formatVersion", "manifest.formatVersion") catch |err| return err;
        if (version != format_version) return fail("schemaVersion {d} does not match formatVersion {d}", .{ version, format_version });
        if (version != 2) return fail("unsupported IR schema/format version {d}; supported versions are legacy 1 (unversioned) and 2", .{version});
    }
    const records_file = str(try field(root, "recordsFile", "manifest"), "manifest.recordsFile") catch |err| return err;
    if (records_file.len == 0) return fail("manifest.recordsFile is empty", .{});

    if (root.get("ignoredTables")) |ignored_v| {
        const ignored = asArray(&ignored_v, "manifest.ignoredTables") catch |err| return err;
        for (ignored) |*iv| _ = readU64(iv, "manifest.ignoredTables[]") catch |err| return err;
    }

    const raw_assemblies = asArray(try field(root, "assemblies", "manifest"), "manifest.assemblies") catch |err| return err;
    const assemblies = arena.alloc(Assembly, raw_assemblies.len) catch return error.OutOfMemory;
    var seen_identity: std.StringHashMapUnmanaged(void) = .{};
    for (raw_assemblies, 0..) |*av, i| {
        const where = std.fmt.allocPrint(arena, "manifest.assemblies[{d}]", .{i}) catch return error.OutOfMemory;
        const ao = asObject(av, where) catch |err| return err;
        checkKeys(ao, &manifest_assembly_keys, where) catch |err| return err;
        requireKeys(ao, &manifest_assembly_keys, where) catch |err| return err;
        const source_index = u32Field(ao, "index", where) catch |err| return err;
        if (source_index != i) return failAt(where, "index must equal array position", .{});
        const identity = str(try field(ao, "identityKey", where), where) catch |err| return err;
        if (identity.len == 0) return failAt(where, "identityKey is empty", .{});
        if (seen_identity.contains(identity)) return failAt(where, "duplicate identityKey '{s}'", .{identity});
        seen_identity.put(arena, identity, {}) catch return error.OutOfMemory;

        const module_v = field(ao, "module", where) catch |err| return err;
        const mo = asObject(module_v, where) catch |err| return err;
        checkKeys(mo, &manifest_module_keys, where) catch |err| return err;
        requireKeys(mo, &manifest_module_keys, where) catch |err| return err;

        var a: Assembly = .{
            .source_index = source_index,
            .identity_key = identity,
            .name = str(try field(ao, "name", where), where) catch |err| return err,
            .version = str(try field(ao, "version", where), where) catch |err| return err,
            .culture = optStr(try field(ao, "culture", where), where) catch |err| return err,
            .public_key_token = optStr(try field(ao, "publicKeyToken", where), where) catch |err| return err,
            .public_key_hex = optStr(try field(ao, "publicKeyHex", where), where) catch |err| return err,
            .flags = u32Field(ao, "flags", where) catch |err| return err,
            .hash_algorithm = scalarText(try field(ao, "hashAlgorithm", where), where, arena) catch |err| return err,
            .path = str(try field(ao, "path", where), where) catch |err| return err,
            .file_size = uintField(ao, "fileSize", where) catch |err| return err,
            .sha256 = str(try field(ao, "sha256", where), where) catch |err| return err,
            .record_count = u32Field(ao, "recordCount", where) catch |err| return err,
            .tables = &.{},
        };
        a.module_name = str(try field(mo, "name", where), where) catch |err| return err;
        {
            const gen = readU64(try field(mo, "generation", where), where) catch |err| return err;
            if (gen > std.math.maxInt(u16)) return failAt(where, "module generation exceeds u16", .{});
            a.module_generation = @intCast(gen);
        }
        a.module_mvid = str(try field(mo, "mvid", where), where) catch |err| return err;
        _ = optStr(try field(mo, "generationId", where), where) catch |err| return err;
        _ = optStr(try field(mo, "baseGenerationId", where), where) catch |err| return err;

        const raw_tables = asArray(try field(ao, "tables", where), where) catch |err| return err;
        const tables = arena.alloc(TableInfo, raw_tables.len) catch return error.OutOfMemory;
        var seen_table: [max_table]bool = std.mem.zeroes([max_table]bool);
        for (raw_tables, 0..) |*tv, ti| {
            const tw = std.fmt.allocPrint(arena, "{s}.tables[{d}]", .{ where, ti }) catch return error.OutOfMemory;
            const to = asObject(tv, tw) catch |err| return err;
            checkKeys(to, &manifest_table_keys, tw) catch |err| return err;
            requireKeys(to, &manifest_table_keys, tw) catch |err| return err;
            const name = str(try field(to, "name", tw), tw) catch |err| return err;
            const tid = u32Field(to, "table", tw) catch |err| return err;
            if (tid >= max_table) return failAt(tw, "table id {d} out of range", .{tid});
            if (seen_table[tid]) return failAt(tw, "duplicate table {d}", .{tid});
            seen_table[tid] = true;
            tables[ti] = .{
                .name = name,
                .table = @intCast(tid),
                .rows = u32Field(to, "rows", tw) catch |err| return err,
                .emitted = u32Field(to, "emitted", tw) catch |err| return err,
            .rid_source = str(try field(to, "ridSource", tw), tw) catch |err| return err,
        };
        if (!std.mem.eql(u8, tables[ti].rid_source, "exact") and
            !std.mem.eql(u8, tables[ti].rid_source, "normalized") and
            !std.mem.eql(u8, tables[ti].rid_source, "none"))
        {
            return failAt(tw, "unknown ridSource '{s}'", .{tables[ti].rid_source});
        }
            if (tables[ti].emitted > tables[ti].rows) return failAt(tw, "emitted exceeds rows", .{});
            a.counts[tid] = tables[ti].emitted;
        }
        a.tables = tables;
        assemblies[i] = a;
    }

    const totals = asObject(try field(root, "totals", "manifest"), "manifest.totals") catch |err| return err;
    checkKeys(totals, &manifest_totals_keys, "manifest.totals") catch |err| return err;
    requireKeys(totals, &manifest_totals_keys, "manifest.totals") catch |err| return err;
    const total_records = u32Field(totals, "records", "manifest.totals") catch |err| return err;
    const by_table = asArray(try field(totals, "byTable", "manifest.totals"), "manifest.totals.byTable") catch |err| return err;
    var totals_sum: u64 = 0;
    for (by_table, 0..) |*tv, ti| {
        const tw = std.fmt.allocPrint(arena, "manifest.totals.byTable[{d}]", .{ti}) catch return error.OutOfMemory;
        const to = asObject(tv, tw) catch |err| return err;
        checkKeys(to, &manifest_totals_table_keys, tw) catch |err| return err;
        requireKeys(to, &manifest_totals_table_keys, tw) catch |err| return err;
        const tid = u32Field(to, "table", tw) catch |err| return err;
        if (tid >= max_table) return failAt(tw, "table id out of range", .{});
        const records = u32Field(to, "records", tw) catch |err| return err;
        totals_sum += records;
    }
    if (totals_sum != total_records) return fail("manifest totals.records does not match byTable", .{});

    return .{ .format_version = version, .schema_version = version, .records_file = records_file, .assemblies = assemblies, .total_records = total_records };
}

// ---------------------------------------------------------------------------
// Records.
// ---------------------------------------------------------------------------

pub const Record = struct {
    kind: Kind,
    table: u8,
    assembly: u32,
    rid: u32,
    obj: *const ObjectMap,
    where: []const u8,
    /// Context the unchecked (post-validation) parsers need.
    ///
    /// It is stored on the record so the lazy accessors do not depend on any
    /// process-wide state: a record always parses against the bundle it came
    /// from.
    ctx: *const ParseCtx,

    pub fn str(self: *const Record, key: []const u8) []const u8 {
        const v = self.obj.getPtr(key) orelse unreachable;
        return switch (v.*) {
            .string => |s| s,
            else => unreachable,
        };
    }
    pub fn optStr(self: *const Record, key: []const u8) ?[]const u8 {
        const v = self.obj.getPtr(key) orelse unreachable;
        return switch (v.*) {
            .null => null,
            .string => |s| s,
            else => unreachable,
        };
    }
    pub fn uint(self: *const Record, key: []const u8) u64 {
        const v = self.obj.getPtr(key) orelse unreachable;
        return readU64(v, self.where) catch unreachable;
    }
    pub fn int(self: *const Record, key: []const u8) i64 {
        const v = self.obj.getPtr(key) orelse unreachable;
        return switch (v.*) {
            .integer => |i| i,
            .number_string => |s| std.fmt.parseInt(i64, s, 10) catch unreachable,
            else => unreachable,
        };
    }
    pub fn boolValue(self: *const Record, key: []const u8) bool {
        const v = self.obj.getPtr(key) orelse unreachable;
        return switch (v.*) {
            .bool => |b| b,
            else => unreachable,
        };
    }
    pub fn handle(self: *const Record, key: []const u8) Handle {
        const v = self.obj.getPtr(key) orelse unreachable;
        return parseHandleUnchecked(v, self.assembly);
    }
    pub fn optHandle(self: *const Record, key: []const u8) ?Handle {
        const h = self.handle(key);
        return if (h.rid == 0) null else h;
    }
    pub fn typeNode(self: *const Record, key: []const u8) *Type {
        const v = self.obj.getPtr(key) orelse unreachable;
        return parseTypeUnchecked(v, self.assembly, self.ctx);
    }
    pub fn methodSig(self: *const Record, key: []const u8) MethodSig {
        const v = self.obj.getPtr(key) orelse unreachable;
        return parseMethodSigUnchecked(v, self.assembly, self.ctx);
    }
    pub fn valueNode(self: *const Record, key: []const u8) *ValueNode {
        const v = self.obj.getPtr(key) orelse unreachable;
        return parseValueUnchecked(v, self.ctx);
    }
    /// The row range a record declares, as a validated pair.
    ///
    /// The loader already checked that both numbers fit into `u32` and that
    /// the range stays inside the addressed table. This accessor keeps that
    /// guarantee explicit: `start + count` cannot overflow, because the loader
    /// rejected a range that would have.
    pub fn range(self: *const Record, key: []const u8) RowRange {
        const o = asObject(self.obj.getPtr(key) orelse unreachable, self.where) catch unreachable;
        const start = u32Field(o, "start", self.where) catch unreachable;
        const count = u32Field(o, "count", self.where) catch unreachable;
        return .{ .start = start, .count = count };
    }
    pub fn handleArray(self: *const Record, key: []const u8) []Handle {
        const items = asArray(self.obj.getPtr(key) orelse unreachable, self.where) catch unreachable;
        const out = self.ctx.arena.alloc(Handle, items.len) catch unreachable;
        for (items, 0..) |*v, i| out[i] = parseHandleUnchecked(v, self.assembly);
        return out;
    }
};

pub const RowRange = struct { start: u32 = 0, count: u32 = 0 };

fn parseHandleUnchecked(v: *const Value, assembly: u32) Handle {
    switch (v.*) {
        .null => return .{ .table = 0, .rid = 0, .assembly = assembly },
        .object => {},
        else => unreachable,
    }
    const o = &v.object;
    const t = uintField(o, "table", "handle") catch unreachable;
    const rid = uintField(o, "rid", "handle") catch unreachable;
    return .{ .table = @intCast(t), .rid = @intCast(rid), .assembly = assembly };
}

const record_envelope_keys = [_][]const u8{ "kind", "table", "assembly", "rid" };

const record_keys = struct {
    const Module = [_][]const u8{ "name", "generation", "mvid", "generationId", "baseGenerationId" };
    const Assembly = [_][]const u8{ "name", "version", "culture", "flags", "hashAlgorithm", "publicKeyHex", "publicKeyToken" };
    const AssemblyRef = [_][]const u8{ "name", "version", "culture", "flags", "hasPublicKey", "publicKeyOrTokenHex", "publicKeyToken", "hashValueHex" };
    const ModuleRef = [_][]const u8{"name"};
    const AssemblyFile = [_][]const u8{ "name", "hashValueHex", "containsMetadata" };
    const ExportedType = [_][]const u8{ "name", "namespace", "attributes", "implementation", "isForwarder" };
    const ManifestResource = [_][]const u8{ "name", "attributes", "offset", "implementation" };
    const TypeRef = [_][]const u8{ "resolutionScope", "name", "namespace" };
    const TypeDef = [_][]const u8{ "name", "namespace", "attributes", "baseType", "fieldRange", "methodRange" };
    const TypeSpec = [_][]const u8{ "signature", "signatureBlobOffset", "signatureBlobLength" };
    const Field = [_][]const u8{ "name", "attributes", "signature", "signatureBlobOffset", "signatureBlobLength" };
    const MethodDef = [_][]const u8{ "name", "attributes", "implAttributes", "signature", "signatureBlobOffset", "signatureBlobLength", "paramRange" };
    const Param = [_][]const u8{ "sequence", "attributes", "name" };
    const InterfaceImpl = [_][]const u8{ "parentType", "interface" };
    const MemberRef = [_][]const u8{ "parent", "name", "signatureKind", "signature", "signatureBlobOffset", "signatureBlobLength" };
    const Constant = [_][]const u8{ "parent", "typeCode", "typeName", "value" };
    const CustomAttribute = [_][]const u8{ "parent", "constructor", "blobOffset", "blobLength", "blobSha256", "value" };
    const FieldMarshal = [_][]const u8{ "parent", "marshalBlobOffset", "marshalBlobLength", "marshalBlobHex", "nativeType" };
    const DeclSecurity = [_][]const u8{ "parent", "action", "actionName", "permissionSetOffset", "permissionSetLength", "permissionSetHex" };
    const ClassLayout = [_][]const u8{ "parent", "packingSize", "size" };
    const FieldLayout = [_][]const u8{ "parent", "offset" };
    const FieldRva = [_][]const u8{ "parent", "rva" };
    const EventMap = [_][]const u8{ "parent", "events" };
    const PropertyMap = [_][]const u8{ "parent", "properties" };
    const Event = [_][]const u8{ "name", "attributes", "type", "accessors" };
    const Property = [_][]const u8{ "name", "attributes", "signature", "accessors" };
    const MethodSemantics = [_][]const u8{ "association", "method", "semantics", "semanticsName" };
    const MethodImpl = [_][]const u8{ "declaringType", "methodBody", "methodDeclaration" };
    const ModuleRefAlias = ModuleRef;
    const ImplMap = [_][]const u8{ "memberForwarded", "importName", "importScope", "attributes" };
    const NestedClass = [_][]const u8{ "nested", "enclosing" };
    const GenericParam = [_][]const u8{ "parent", "index", "attributes", "name" };
    const GenericParamConstraint = [_][]const u8{ "owner", "type" };
    const MethodSpec = [_][]const u8{ "method", "arguments", "signatureBlobOffset", "signatureBlobLength" };
    const StandAloneSig = [_][]const u8{ "signatureKind", "signature", "locals", "header", "callingConvention", "callingConventionName", "signatureBlobOffset", "signatureBlobLength" };
};

fn recordKeys(kind: Kind) []const []const u8 {
    return switch (kind) {
        .Module => &record_keys.Module,
        .Assembly => &record_keys.Assembly,
        .AssemblyRef => &record_keys.AssemblyRef,
        .ModuleRef => &record_keys.ModuleRef,
        .AssemblyFile => &record_keys.AssemblyFile,
        .ExportedType => &record_keys.ExportedType,
        .ManifestResource => &record_keys.ManifestResource,
        .TypeRef => &record_keys.TypeRef,
        .TypeDef => &record_keys.TypeDef,
        .TypeSpec => &record_keys.TypeSpec,
        .Field => &record_keys.Field,
        .MethodDef => &record_keys.MethodDef,
        .Param => &record_keys.Param,
        .InterfaceImpl => &record_keys.InterfaceImpl,
        .MemberRef => &record_keys.MemberRef,
        .Constant => &record_keys.Constant,
        .CustomAttribute => &record_keys.CustomAttribute,
        .FieldMarshal => &record_keys.FieldMarshal,
        .DeclSecurity => &record_keys.DeclSecurity,
        .ClassLayout => &record_keys.ClassLayout,
        .FieldLayout => &record_keys.FieldLayout,
        .FieldRva => &record_keys.FieldRva,
        .EventMap => &record_keys.EventMap,
        .Event => &record_keys.Event,
        .PropertyMap => &record_keys.PropertyMap,
        .Property => &record_keys.Property,
        .MethodSemantics => &record_keys.MethodSemantics,
        .MethodImpl => &record_keys.MethodImpl,
        .ImplMap => &record_keys.ImplMap,
        .NestedClass => &record_keys.NestedClass,
        .GenericParam => &record_keys.GenericParam,
        .GenericParamConstraint => &record_keys.GenericParamConstraint,
        .MethodSpec => &record_keys.MethodSpec,
        .StandAloneSig => &record_keys.StandAloneSig,
    };
}

const handle_keys = [_][]const u8{ "table", "rid" };
const range_keys = [_][]const u8{ "start", "count" };

const LoadCtx = struct {
    arena: std.mem.Allocator,
    manifest: *const Manifest,
    counts: [][max_table]u32,
    declared: [][max_table]u32,
    records: std.ArrayListUnmanaged(Record) = .empty,
    seen: std.AutoHashMapUnmanaged(u64, void) = .{},
    format_version: u32,
    /// Context handed to every record, so the lazy accessors parse against
    /// the bundle they belong to instead of a process-wide variable.
    parse_ctx: *const ParseCtx,
};

fn validateHandle(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx) LoadError!void {
    switch (v.*) {
        .null => return,
        .object => {},
        else => return failAt(where, "expected handle object or null", .{}),
    }
    const o = asObject(v, where) catch |err| return err;
    checkKeys(o, &handle_keys, where) catch |err| return err;
    requireKeys(o, &handle_keys, where) catch |err| return err;
    const tid = u32Field(o, "table", where) catch |err| return err;
    if (tid >= max_table) return failAt(where, "handle table {d} out of range", .{tid});
    const rid = u32Field(o, "rid", where) catch |err| return err;
    if (rid == 0) return failAt(where, "handle rid must be non-zero", .{});
    const count = ctx.declared[assembly][tid];
    if (rid > count) return failAt(where, "handle rid {d} exceeds emitted rows {d} of table {d}", .{ rid, count, tid });
}

fn validateHandleArray(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx) LoadError!void {
    const items = asArray(v, where) catch |err| return err;
    for (items, 0..) |*iv, i| {
        const iw = std.fmt.allocPrint(ctx.arena, "{s}[{d}]", .{ where, i }) catch return error.OutOfMemory;
        validateHandle(iv, iw, assembly, ctx) catch |err| return err;
    }
}

/// Validate a row range that addresses another table of the same assembly.
///
/// A range names a 1-based start RID and a row count in the addressed table.
/// The unchecked accessor later turns it into `start + count` and into a global
/// row id, so the loader has to guarantee three things that the accessor
/// cannot check itself:
///
/// - both numbers fit into `u32`,
/// - `start + count` does not overflow, and
/// - the range stays inside the addressed table of the declaring assembly.
///
/// Without the last check a corrupt range makes the loader read rows of a
/// different type as if they belonged to the range, which is a silent
/// misinterpretation of the metadata rather than a clean rejection.
fn validateRange(
    v: *const Value,
    where: []const u8,
    assembly: u32,
    table: Table,
    ctx: *const LoadCtx,
) LoadError!void {
    const o = asObject(v, where) catch |err| return err;
    checkKeys(o, &range_keys, where) catch |err| return err;
    requireKeys(o, &range_keys, where) catch |err| return err;
    const start = u32Field(o, "start", where) catch |err| return err;
    const count = u32Field(o, "count", where) catch |err| return err;

    // `start + count` must not wrap; the row range is used as an exclusive
    // end index.
    const end = std.math.add(u32, start, count) catch {
        return failAt(where, "range start {d} + count {d} overflows u32", .{ start, count });
    };

    if (count == 0) {
        // An empty range still must not point before the first row.
        if (start == 0) return failAt(where, "empty range must not use start 0", .{});
        return;
    }
    if (start == 0) return failAt(where, "non-empty range must not use start 0", .{});

    const rows = ctx.declared[assembly][@intFromEnum(table)];
    if (end - 1 > rows) {
        return failAt(where, "range {d}..{d} exceeds the {d} rows of table {s}", .{
            start,
            end,
            rows,
            @tagName(table),
        });
    }
}

fn validateStringArray(v: *const Value, where: []const u8) LoadError!void {
    const items = asArray(v, where) catch |err| return err;
    for (items, 0..) |*iv, i| {
        const iw = std.fmt.allocPrint(std.heap.page_allocator, "{s}[{d}]", .{ where, i }) catch return error.OutOfMemory;
        _ = str(iv, iw) catch |err| return err;
    }
}

fn validateRecordKind(kind: Kind, o: *const ObjectMap, where: []const u8, assembly: u32, ctx: *const LoadCtx) LoadError!void {
    const keys = recordKeys(kind);
    var it = o.iterator();
    while (it.next()) |entry| {
        var ok = false;
        for (record_envelope_keys) |k| if (std.mem.eql(u8, entry.key_ptr.*, k)) {
            ok = true;
            break;
        };
        if (!ok) for (keys) |k| if (std.mem.eql(u8, entry.key_ptr.*, k)) {
            ok = true;
            break;
        };
        if (!ok) return failAt(where, "unknown field '{s}'", .{entry.key_ptr.*});
    }
    for (keys) |key| {
        const v = o.getPtr(key) orelse continue;
        const kw = std.fmt.allocPrint(ctx.arena, "{s}.{s}", .{ where, key }) catch return error.OutOfMemory;
        const is_handle = std.mem.eql(u8, key, "parent") or std.mem.eql(u8, key, "constructor") or
            std.mem.eql(u8, key, "resolutionScope") or std.mem.eql(u8, key, "baseType") or
            std.mem.eql(u8, key, "implementation") or std.mem.eql(u8, key, "interface") or
            std.mem.eql(u8, key, "parentType") or std.mem.eql(u8, key, "memberForwarded") or
            std.mem.eql(u8, key, "importScope") or std.mem.eql(u8, key, "nested") or
            std.mem.eql(u8, key, "enclosing") or std.mem.eql(u8, key, "owner") or
            std.mem.eql(u8, key, "type") or std.mem.eql(u8, key, "method") or
            std.mem.eql(u8, key, "methodBody") or std.mem.eql(u8, key, "methodDeclaration") or
            std.mem.eql(u8, key, "association") or std.mem.eql(u8, key, "declaringType") or
            std.mem.eql(u8, key, "generic");
        if (is_handle) {
            validateHandle(v, kw, assembly, ctx) catch |err| return err;
            continue;
        }
        if (std.mem.eql(u8, key, "fieldRange") or std.mem.eql(u8, key, "methodRange") or std.mem.eql(u8, key, "paramRange")) {
            const table: Table = if (std.mem.eql(u8, key, "fieldRange"))
                .Field
            else if (std.mem.eql(u8, key, "methodRange"))
                .MethodDef
            else
                .Param;
            validateRange(v, kw, assembly, table, ctx) catch |err| return err;
            continue;
        }
        if (std.mem.eql(u8, key, "events") or std.mem.eql(u8, key, "properties") or std.mem.eql(u8, key, "arguments")) {
            if (std.mem.eql(u8, key, "arguments") and kind == .MethodSpec) {
                const args = asArray(v, kw) catch |err| return err;
                for (args, 0..) |*av, ai| {
                    const aw = std.fmt.allocPrint(ctx.arena, "{s}[{d}]", .{ kw, ai }) catch return error.OutOfMemory;
                    _ = parseType(av, aw, assembly, ctx, 0) catch |err| return err;
                }
            } else validateHandleArray(v, kw, assembly, ctx) catch |err| return err;
            continue;
        }
        if (std.mem.eql(u8, key, "signature")) {
            if (kind == .MemberRef or kind == .StandAloneSig) {
                const sk_obj = o.getPtr("signatureKind") orelse unreachable;
                const sk = str(sk_obj, kw) catch |err| return err;
                if (std.mem.eql(u8, sk, "method")) {
                    _ = parseMethodSig(v, kw, assembly, ctx, 0) catch |err| return err;
                } else if (std.mem.eql(u8, sk, "field")) {
                    _ = parseType(v, kw, assembly, ctx, 0) catch |err| return err;
                } else return failAt(kw, "unknown signatureKind '{s}'", .{sk});
            } else if (kind == .Property or kind == .MethodDef) {
                _ = parseMethodSig(v, kw, assembly, ctx, 0) catch |err| return err;
            } else {
                _ = parseType(v, kw, assembly, ctx, 0) catch |err| return err;
            }
            continue;
        }
        if (std.mem.eql(u8, key, "value")) {
            if (kind == .CustomAttribute) {
                const cao = asObject(v, kw) catch |err| return err;
                checkKeys(cao, &.{ "fixedArguments", "namedArguments" }, kw) catch |err| return err;
                requireKeys(cao, &.{ "fixedArguments", "namedArguments" }, kw) catch |err| return err;
                const fixed = asArray(try field(cao, "fixedArguments", kw), kw) catch |err| return err;
                for (fixed, 0..) |*fv, fi| {
                    const fw = std.fmt.allocPrint(ctx.arena, "{s}.fixedArguments[{d}]", .{ kw, fi }) catch return error.OutOfMemory;
                    const fo = asObject(fv, fw) catch |err| return err;
                    checkKeys(fo, &.{ "type", "value" }, fw) catch |err| return err;
                    requireKeys(fo, &.{ "type", "value" }, fw) catch |err| return err;
                    _ = parseType(try field(fo, "type", fw), fw, assembly, ctx, 0) catch |err| return err;
                    _ = parseValue(try field(fo, "value", fw), fw, assembly, ctx, 0) catch |err| return err;
                }
                const named = asArray(try field(cao, "namedArguments", kw), kw) catch |err| return err;
                for (named, 0..) |*nv, ni| {
                    const nw = std.fmt.allocPrint(ctx.arena, "{s}.namedArguments[{d}]", .{ kw, ni }) catch return error.OutOfMemory;
                    const no = asObject(nv, nw) catch |err| return err;
                    checkKeys(no, &.{ "kind", "name", "type", "value" }, nw) catch |err| return err;
                    requireKeys(no, &.{ "kind", "name", "type", "value" }, nw) catch |err| return err;
                    const nk = str(try field(no, "kind", nw), nw) catch |err| return err;
                    if (!std.mem.eql(u8, nk, "field") and !std.mem.eql(u8, nk, "property")) return failAt(nw, "unknown named argument kind '{s}'", .{nk});
                    _ = str(try field(no, "name", nw), nw) catch |err| return err;
                    _ = parseType(try field(no, "type", nw), nw, assembly, ctx, 0) catch |err| return err;
                    _ = parseValue(try field(no, "value", nw), nw, assembly, ctx, 0) catch |err| return err;
                }
            } else {
                _ = parseValue(v, kw, assembly, ctx, 0) catch |err| return err;
            }
            continue;
        }
        if (std.mem.eql(u8, key, "accessors")) {
            switch (v.*) {
                .array => validateHandleArray(v, kw, assembly, ctx) catch |err| return err,
                .object => {
                    const acc = &v.object;
                    checkKeys(acc, &.{ "adder", "remover", "raiser", "others", "getter", "setter" }, kw) catch |err| return err;
                    var ait = acc.iterator();
                    while (ait.next()) |e| {
                        const aw = std.fmt.allocPrint(ctx.arena, "{s}.{s}", .{ kw, e.key_ptr.* }) catch return error.OutOfMemory;
                        if (std.mem.eql(u8, e.key_ptr.*, "others")) {
                            validateHandleArray(e.value_ptr, aw, assembly, ctx) catch |err| return err;
                        } else validateHandle(e.value_ptr, aw, assembly, ctx) catch |err| return err;
                    }
                },
                else => return failAt(kw, "expected accessors array or object", .{}),
            }
            continue;
        }
        if (std.mem.eql(u8, key, "locals")) {
            const items = asArray(v, kw) catch |err| return err;
            for (items, 0..) |*lv, li| {
                const lw = std.fmt.allocPrint(ctx.arena, "{s}[{d}]", .{ kw, li }) catch return error.OutOfMemory;
                _ = parseType(lv, lw, assembly, ctx, 0) catch |err| return err;
            }
            continue;
        }
        if (std.mem.eql(u8, key, "kind") or std.mem.eql(u8, key, "name") or
            std.mem.eql(u8, key, "namespace") or std.mem.eql(u8, key, "culture") or
            std.mem.eql(u8, key, "version") or
            std.mem.eql(u8, key, "publicKeyHex") or std.mem.eql(u8, key, "publicKeyToken") or
            std.mem.eql(u8, key, "publicKeyOrTokenHex") or std.mem.eql(u8, key, "hashValueHex") or
            std.mem.eql(u8, key, "marshalBlobHex") or std.mem.eql(u8, key, "permissionSetHex") or
            std.mem.eql(u8, key, "blobSha256") or std.mem.eql(u8, key, "importName") or
            std.mem.eql(u8, key, "semanticsName") or std.mem.eql(u8, key, "signatureKind") or
            std.mem.eql(u8, key, "typeName") or std.mem.eql(u8, key, "callingConventionName") or
            std.mem.eql(u8, key, "mvid"))
        {
            if (v.* == .null) continue;
            _ = str(v, kw) catch |err| return err;
            continue;
        }
        // Everything else is a numeric or boolean scalar.
        switch (v.*) {
            .integer, .number_string, .bool, .string, .null => {},
            else => return failAt(kw, "expected scalar", .{}),
        }
    }
}

fn parseRecord(arena: std.mem.Allocator, v: *const Value, ctx: *const LoadCtx) LoadError!Record {
    const where = "records[]";
    const o = asObject(v, where) catch |err| return err;

    const kind_name = str(try field(o, "kind", where), where) catch |err| return err;
    const kind = Kind.fromName(kind_name) orelse return fail("unknown record kind '{s}'", .{kind_name});
    const table = u32Field(o, "table", where) catch |err| return err;
    if (table >= max_table) return failAt(where, "table {d} out of range", .{table});
    if (table != @intFromEnum(kind.table())) return failAt(where, "kind {s} has table {d}, expected {d}", .{ kind_name, table, @intFromEnum(kind.table()) });
    const assembly = u32Field(o, "assembly", where) catch |err| return err;
    if (assembly >= ctx.manifest.assemblies.len) return failAt(where, "assembly {d} out of range", .{assembly});
    const rid = u32Field(o, "rid", where) catch |err| return err;
    if (rid == 0) return failAt(where, "rid must be non-zero", .{});
    if (rid > ctx.declared[assembly][table]) return failAt(where, "rid {d} exceeds emitted rows {d}", .{ rid, ctx.declared[assembly][table] });

    const rec_where = std.fmt.allocPrint(arena, "records[{s}#{d}.{d}]", .{ kind_name, assembly, rid }) catch return error.OutOfMemory;
    validateRecordKind(kind, o, rec_where, assembly, ctx) catch |err| return err;
    return .{
        .kind = kind,
        .table = @intCast(table),
        .assembly = assembly,
        .rid = rid,
        .obj = o,
        .where = rec_where,
        .ctx = ctx.parse_ctx,
    };
}

// ---------------------------------------------------------------------------
// TypeNode / MethodSig / CAValue validation.
// ---------------------------------------------------------------------------

fn typeKeys(tag: TypeTag) []const []const u8 {
    return switch (tag) {
        .primitive => &.{ "kind", "code", "name" },
        .typedef, .typeref, .typespec => &.{ "kind", "handle", "rawTypeKind" },
        .modified => &.{ "kind", "required", "modifier", "unmodified" },
        .pointer, .byref, .szarray, .pinned => &.{ "kind", "element" },
        .array => &.{ "kind", "element", "rank", "sizes", "lowerBounds" },
        .genericInst => &.{ "kind", "generic", "arguments" },
        .genericTypeParam, .genericMethodParam => &.{ "kind", "index" },
        .functionPointer => &.{ "kind", "signature" },
        .serializedType => &.{ "kind", "name" },
        .systemType => &.{"kind"},
    };
}

fn typeTagFromName(name: []const u8) ?TypeTag {
    inline for (std.meta.tags(TypeTag)) |t| if (std.mem.eql(u8, name, @tagName(t))) return t;
    return null;
}

fn parseModifier(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx, depth: u32) LoadError!*Type {
    if (ctx.format_version == 1) {
        try validateHandle(v, where, assembly, ctx);
        const h = parseHandleUnchecked(v, assembly);
        const out = ctx.arena.create(Type) catch return error.OutOfMemory;
        const named: Named = .{ .handle = h, .raw_type_kind = "0" };
        out.* = switch (h.table) {
            @intFromEnum(Table.TypeDef) => .{ .typedef = named },
            @intFromEnum(Table.TypeRef) => .{ .typeref = named },
            else => return failAt(where, "legacy modifier handle table {d} is not TypeDef or TypeRef", .{h.table}),
        };
        return out;
    }
    const node = try parseType(v, where, assembly, ctx, depth);
    const named = namedOf(node) orelse return failAt(where, "v2 modifier must be a typedef or typeref named node", .{});
    if (named.handle.table == @intFromEnum(Table.TypeSpec)) return failAt(where, "modifier cannot name a TypeSpec", .{});
    return node;
}

fn parseType(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx, depth: u32) LoadError!*Type {
    if (depth > max_nesting_depth) return failAt(where, "type node nesting too deep", .{});
    const o = asObject(v, where) catch |err| return err;
    const tag_name = str(try field(o, "kind", where), where) catch |err| return err;
    const tag = typeTagFromName(tag_name) orelse return failAt(where, "unknown TypeNode kind '{s}'", .{tag_name});
    checkKeys(o, typeKeys(tag), where) catch |err| return err;
    for (typeKeys(tag)) |key| _ = field(o, key, where) catch |err| return err;

    const out = ctx.arena.create(Type) catch return error.OutOfMemory;
    switch (tag) {
        .primitive => {
            const code = u32Field(o, "code", where) catch |err| return err;
            if (code > 0xff) return failAt(where, "primitive code out of range", .{});
            const name = str(try field(o, "name", where), where) catch |err| return err;
            out.* = .{ .primitive = .{ .code = @intCast(code), .name = name } };
        },
        .typedef, .typeref, .typespec => {
            const hv = field(o, "handle", where) catch |err| return err;
            validateHandle(hv, where, assembly, ctx) catch |err| return err;
            const h = parseHandleUnchecked(hv, assembly);
            const expected: u8 = switch (tag) {
                .typedef => @intFromEnum(Table.TypeDef),
                .typeref => @intFromEnum(Table.TypeRef),
                .typespec => @intFromEnum(Table.TypeSpec),
                else => unreachable,
            };
            if (h.table != expected) return failAt(where, "named type handle table {d}, expected {d}", .{ h.table, expected });
            const raw = u32Field(o, "rawTypeKind", where) catch |err| return err;
            if (raw != 0 and raw != 17 and raw != 18) return failAt(where, "rawTypeKind must be 0, 17 or 18", .{});
            const raw_text = std.fmt.allocPrint(ctx.arena, "{d}", .{raw}) catch return error.OutOfMemory;
            const n: Named = .{ .handle = h, .raw_type_kind = raw_text };
            out.* = switch (tag) {
                .typedef => .{ .typedef = n },
                .typeref => .{ .typeref = n },
                .typespec => .{ .typespec = n },
                else => unreachable,
            };
        },
        .modified => {
            const required = boolField(o, "required", where) catch |err| return err;
            const mv = field(o, "modifier", where) catch |err| return err;
            const modifier = parseModifier(mv, where, assembly, ctx, depth + 1) catch |err| return err;
            const child = parseType(try field(o, "unmodified", where), where, assembly, ctx, depth + 1) catch |err| return err;
            out.* = .{ .modified = .{ .required = required, .modifier = modifier, .unmodified = child } };
        },
        .pointer, .byref, .szarray, .pinned => {
            const child = parseType(try field(o, "element", where), where, assembly, ctx, depth + 1) catch |err| return err;
            out.* = switch (tag) {
                .pointer => .{ .pointer = child },
                .byref => .{ .byref = child },
                .szarray => .{ .szarray = child },
                .pinned => .{ .pinned = child },
                else => unreachable,
            };
        },
        .array => {
            const child = parseType(try field(o, "element", where), where, assembly, ctx, depth + 1) catch |err| return err;
            const rank = u32Field(o, "rank", where) catch |err| return err;
            const sizes_v = asArray(try field(o, "sizes", where), where) catch |err| return err;
            const lowers_v = asArray(try field(o, "lowerBounds", where), where) catch |err| return err;
            const sizes = ctx.arena.alloc(u32, sizes_v.len) catch return error.OutOfMemory;
            if (rank == 0 or rank > 32) return failAt(where, "array rank {d} outside 1..32", .{rank});
            if (sizes_v.len > rank or lowers_v.len > rank) return failAt(where, "array sizes/lowerBounds exceed rank {d}", .{rank});
            for (sizes_v, 0..) |*sv, i| {
                const size = readU64(sv, where) catch |err| return err;
                if (size > std.math.maxInt(u32)) return failAt(where, "array size exceeds u32", .{});
                sizes[i] = @intCast(size);
            }
            const lowers = ctx.arena.alloc(i64, lowers_v.len) catch return error.OutOfMemory;
            for (lowers_v, 0..) |*lv, i| lowers[i] = readI64(lv, where) catch |err| return err;
            out.* = .{ .array = .{ .element = child, .rank = @intCast(rank), .sizes = sizes, .lower_bounds = lowers } };
        },
        .genericInst => {
            const generic = parseType(try field(o, "generic", where), where, assembly, ctx, depth + 1) catch |err| return err;
            const args_v = asArray(try field(o, "arguments", where), where) catch |err| return err;
            const args = ctx.arena.alloc(*Type, args_v.len) catch return error.OutOfMemory;
            for (args_v, 0..) |*av, i| args[i] = parseType(av, where, assembly, ctx, depth + 1) catch |err| return err;
            out.* = .{ .genericInst = .{ .generic = generic, .arguments = args } };
        },
        .genericTypeParam, .genericMethodParam => {
            const idx = u32Field(o, "index", where) catch |err| return err;
            out.* = if (tag == .genericTypeParam) .{ .genericTypeParam = @intCast(idx) } else .{ .genericMethodParam = @intCast(idx) };
        },
        .functionPointer => {
            const sig = parseMethodSig(try field(o, "signature", where), where, assembly, ctx, depth + 1) catch |err| return err;
            out.* = .{ .functionPointer = sig };
        },
        .serializedType => {
            out.* = .{ .serializedType = str(try field(o, "name", where), where) catch |err| return err };
        },
        .systemType => out.* = .systemType,
    }
    return out;
}

fn parseModifierUnchecked(v: *const Value, assembly: u32, ctx: *const ParseCtx) *Type {
    const arena = ctx.arena;
    if (ctx.format_version == 2) return parseTypeUnchecked(v, assembly, ctx);
    const h = parseHandleUnchecked(v, assembly);
    const out = arena.create(Type) catch unreachable;
    const named: Named = .{ .handle = h, .raw_type_kind = "0" };
    out.* = switch (h.table) {
        @intFromEnum(Table.TypeDef) => .{ .typedef = named },
        @intFromEnum(Table.TypeRef) => .{ .typeref = named },
        else => unreachable,
    };
    return out;
}

fn parseTypeUnchecked(v: *const Value, assembly: u32, ctx: *const ParseCtx) *Type {
    const arena = ctx.arena;
    const o = &v.object;
    const tag = typeTagFromName(o.get("kind").?.string) orelse unreachable;
    const out = arena.create(Type) catch unreachable;
    switch (tag) {
        .primitive => out.* = .{ .primitive = .{ .code = @intCast(o.get("code").?.integer), .name = o.get("name").?.string } },
        .typedef, .typeref, .typespec => {
            const h = parseHandleUnchecked(o.getPtr("handle").?, assembly);
            const raw = o.get("rawTypeKind").?.integer;
            const raw_text = std.fmt.allocPrint(arena, "{d}", .{raw}) catch unreachable;
            const n: Named = .{ .handle = h, .raw_type_kind = raw_text };
            out.* = switch (tag) {
                .typedef => .{ .typedef = n },
                .typeref => .{ .typeref = n },
                .typespec => .{ .typespec = n },
                else => unreachable,
            };
        },
        .modified => out.* = .{ .modified = .{
            .required = o.get("required").?.bool,
            .modifier = parseModifierUnchecked(o.getPtr("modifier").?, assembly, ctx),
            .unmodified = parseTypeUnchecked(o.getPtr("unmodified").?, assembly, ctx),
        } },
        .pointer => out.* = .{ .pointer = parseTypeUnchecked(o.getPtr("element").?, assembly, ctx) },
        .byref => out.* = .{ .byref = parseTypeUnchecked(o.getPtr("element").?, assembly, ctx) },
        .szarray => out.* = .{ .szarray = parseTypeUnchecked(o.getPtr("element").?, assembly, ctx) },
        .pinned => out.* = .{ .pinned = parseTypeUnchecked(o.getPtr("element").?, assembly, ctx) },
        .array => {
            const sizes_v = o.get("sizes").?.array.items;
            const sizes = arena.alloc(u32, sizes_v.len) catch unreachable;
            for (sizes_v, 0..) |sv, i| sizes[i] = @intCast(sv.integer);
            const lowers_v = o.get("lowerBounds").?.array.items;
            const lowers = arena.alloc(i64, lowers_v.len) catch unreachable;
            for (lowers_v, 0..) |lv, i| lowers[i] = lv.integer;
            out.* = .{ .array = .{
                .element = parseTypeUnchecked(o.getPtr("element").?, assembly, ctx),
                .rank = @intCast(o.get("rank").?.integer),
                .sizes = sizes,
                .lower_bounds = lowers,
            } };
        },
        .genericInst => {
            const args_v = o.get("arguments").?.array.items;
            const args = arena.alloc(*Type, args_v.len) catch unreachable;
            for (args_v, 0..) |*av, i| args[i] = parseTypeUnchecked(av, assembly, ctx);
            out.* = .{ .genericInst = .{ .generic = parseTypeUnchecked(o.getPtr("generic").?, assembly, ctx), .arguments = args } };
        },
        .genericTypeParam => out.* = .{ .genericTypeParam = @intCast(o.get("index").?.integer) },
        .genericMethodParam => out.* = .{ .genericMethodParam = @intCast(o.get("index").?.integer) },
        .functionPointer => out.* = .{ .functionPointer = parseMethodSigUnchecked(o.getPtr("signature").?, assembly, ctx) },
        .serializedType => out.* = .{ .serializedType = o.get("name").?.string },
        .systemType => out.* = .systemType,
    }
    return out;
}

const method_sig_keys = [_][]const u8{
    "header", "callingConvention", "callingConventionName", "attributes", "generic", "instance",
    "explicitThis", "genericParameterCount", "requiredParameterCount", "returnType", "parameterTypes",
};

fn parseMethodSig(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx, depth: u32) LoadError!MethodSig {
    if (depth > max_nesting_depth) return failAt(where, "method signature nesting too deep", .{});
    const o = asObject(v, where) catch |err| return err;
    checkKeys(o, &method_sig_keys, where) catch |err| return err;
    for (method_sig_keys) |k| _ = field(o, k, where) catch |err| return err;
    const header = u32Field(o, "header", where) catch |err| return err;
    if (header > 0xff) return failAt(where, "method signature header out of range", .{});
    const cc = u32Field(o, "callingConvention", where) catch |err| return err;
    if (cc > 0x0f) return failAt(where, "calling convention out of range", .{});
    const cc_name = str(try field(o, "callingConventionName", where), where) catch |err| return err;
    _ = u32Field(o, "attributes", where) catch |err| return err;
    const generic = boolField(o, "generic", where) catch |err| return err;
    const instance = boolField(o, "instance", where) catch |err| return err;
    const explicit_this = boolField(o, "explicitThis", where) catch |err| return err;
    const gp_count = u32Field(o, "genericParameterCount", where) catch |err| return err;
    const rp_count = u32Field(o, "requiredParameterCount", where) catch |err| return err;
    const ret = parseType(try field(o, "returnType", where), where, assembly, ctx, depth + 1) catch |err| return err;
    const params_v = asArray(try field(o, "parameterTypes", where), where) catch |err| return err;
    const params = ctx.arena.alloc(*Type, params_v.len) catch return error.OutOfMemory;
    for (params_v, 0..) |*pv, i| params[i] = parseType(pv, where, assembly, ctx, depth + 1) catch |err| return err;
    return .{
        .header = @intCast(header),
        .calling_convention = @intCast(cc),
        .calling_convention_name = cc_name,
        .attributes = @intCast(u32Field(o, "attributes", where) catch |err| return err),
        .generic = generic,
        .instance = instance,
        .explicit_this = explicit_this,
        .generic_parameter_count = @intCast(gp_count),
        .required_parameter_count = @intCast(rp_count),
        .return_type = ret,
        .parameter_types = params,
    };
}

fn parseMethodSigUnchecked(v: *const Value, assembly: u32, ctx: *const ParseCtx) MethodSig {
    const o = &v.object;
    const arena = ctx.arena;
    const count = o.get("parameterTypes").?.array.items.len;
    const params = arena.alloc(*Type, count) catch unreachable;
    for (o.get("parameterTypes").?.array.items, 0..) |*pv, i| params[i] = parseTypeUnchecked(pv, assembly, ctx);
    return .{
        .header = @intCast(o.get("header").?.integer),
        .calling_convention = @intCast(o.get("callingConvention").?.integer),
        .calling_convention_name = o.get("callingConventionName").?.string,
        .attributes = @intCast(o.get("attributes").?.integer),
        .generic = o.get("generic").?.bool,
        .instance = o.get("instance").?.bool,
        .explicit_this = o.get("explicitThis").?.bool,
        .generic_parameter_count = @intCast(o.get("genericParameterCount").?.integer),
        .required_parameter_count = @intCast(o.get("requiredParameterCount").?.integer),
        .return_type = parseTypeUnchecked(o.getPtr("returnType").?, assembly, ctx),
        .parameter_types = params,
    };
}

fn valueTagFromName(name: []const u8) ?ValueTag {
    if (std.mem.eql(u8, name, "enum")) return .enum_;
    if (std.mem.eql(u8, name, "boxed")) return .boxed;
    inline for (std.meta.tags(ValueTag)) |t| {
        if (t != .enum_ and t != .boxed and std.mem.eql(u8, name, @tagName(t))) return t;
    }
    return null;
}

fn valueKeys(tag: ValueTag) []const []const u8 {
    return switch (tag) {
        .boolean => &.{ "kind", "value" },
        .char => &.{ "kind", "code", "value" },
        .int => &.{ "kind", "typeCode", "signed", "width", "bits", "value" },
        .float => &.{ "kind", "typeCode", "width", "bits" },
        .string => &.{ "kind", "value" },
        .value => &.{ "kind", "value" },
        .null => &.{ "kind" },
        .enum_ => &.{ "kind", "type", "underlyingType", "value" },
        .type => &.{ "kind", "serializedName" },
        .array => &.{ "kind", "elementType", "items" },
        .boxed => &.{ "kind", "type", "value" },
    };
}

fn parsePrimitiveCode(v: *const Value, where: []const u8) LoadError!Prim {
    const o = asObject(v, where) catch |err| return err;
    checkKeys(o, &.{ "code", "name" }, where) catch |err| return err;
    requireKeys(o, &.{ "code", "name" }, where) catch |err| return err;
    const code = u32Field(o, "code", where) catch |err| return err;
    if (code > 0xff) return failAt(where, "primitive code out of range", .{});
    return std.enums.fromInt(Prim, @as(u8, @intCast(code))) orelse failAt(where, "unknown primitive code {d}", .{code});
}

fn parseValue(v: *const Value, where: []const u8, assembly: u32, ctx: *const LoadCtx, depth: u32) LoadError!*ValueNode {
    if (depth > max_nesting_depth) return failAt(where, "value node nesting too deep", .{});
    const o = asObject(v, where) catch |err| return err;
    const tag_name = str(try field(o, "kind", where), where) catch |err| return err;
    const tag = valueTagFromName(tag_name) orelse return failAt(where, "unknown CAValue tag '{s}'", .{tag_name});
    checkKeys(o, valueKeys(tag), where) catch |err| return err;
    const arena = ctx.arena;
    const out = arena.create(ValueNode) catch return error.OutOfMemory;
    out.* = .{ .tag = tag };
    switch (tag) {
        .boolean => out.boolean = (try field(o, "value", where)).*.bool,
        .char => {
            const code = u32Field(o, "code", where) catch |err| return err;
            if (code > 0xffff) return failAt(where, "char code out of range", .{});
            out.char_code = @intCast(code);
            _ = str(try field(o, "value", where), where) catch |err| return err;
        },
        .int => {
            const type_code = u32Field(o, "typeCode", where) catch |err| return err;
            const signed = boolField(o, "signed", where) catch |err| return err;
            const width = u32Field(o, "width", where) catch |err| return err;
            if (width != 8 and width != 16 and width != 32 and width != 64) return failAt(where, "invalid int width {d}", .{width});
            const bits = parseHexBits(field(o, "bits", where) catch |err| return err, where) catch |err| return err;
            out.int = .{ .type_code = @intCast(type_code), .signed = signed, .width = @intCast(width), .bits = bits };
        },
        .float => {
            const type_code = u32Field(o, "typeCode", where) catch |err| return err;
            const width = u32Field(o, "width", where) catch |err| return err;
            if (width != 32 and width != 64) return failAt(where, "invalid float width {d}", .{width});
            out.float = .{ .type_code = @intCast(type_code), .width = @intCast(width), .bits = parseHexBits(field(o, "bits", where) catch |err| return err, where) catch |err| return err };
        },
        .string, .value => out.string = optStr(try field(o, "value", where), where) catch |err| return err,
        .null => {},
        .enum_ => {
            const tn = parseType(try field(o, "type", where), where, assembly, ctx, 0) catch |err| return err;
            const underlying = parsePrimitiveCode(field(o, "underlyingType", where) catch |err| return err, where) catch |err| return err;
            const vv = parseValue(try field(o, "value", where), where, assembly, ctx, depth + 1) catch |err| return err;
            out.enum_ = .{ .type_node = tn, .underlying = underlying, .value = vv };
        },
        .type => out.type_name = str(try field(o, "serializedName", where), where) catch |err| return err,
        .array => {
            _ = parseType(try field(o, "elementType", where), where, assembly, ctx, 0) catch |err| return err;
            const items_v = asArray(try field(o, "items", where), where) catch |err| return err;
            const items = arena.alloc(*ValueNode, items_v.len) catch return error.OutOfMemory;
            for (items_v, 0..) |*iv, i| items[i] = parseValue(iv, where, assembly, ctx, depth + 1) catch |err| return err;
            out.items = items;
        },
        .boxed => {
            out.boxed_type = parseType(try field(o, "type", where), where, assembly, ctx, 0) catch |err| return err;
            out.boxed_value = parseValue(try field(o, "value", where), where, assembly, ctx, depth + 1) catch |err| return err;
        },
    }
    return out;
}

fn parseValueUnchecked(v: *const Value, ctx: *const ParseCtx) *ValueNode {
    return parseValueUncheckedAt(v, ctx, 0);
}

/// The unchecked counterpart of `parseValue`.
///
/// The strict loader validates every value node before this parser sees it,
/// and validation enforces `max_nesting_depth`, so the recursion here is
/// already bounded. The depth is tracked anyway so that a future change
/// cannot turn a missing validation into a stack overflow.
fn parseValueUncheckedAt(v: *const Value, ctx: *const ParseCtx, depth: u32) *ValueNode {
    if (depth > max_nesting_depth) unreachable;
    const o = &v.object;
    const arena = ctx.arena;
    const tag = valueTagFromName(o.get("kind").?.string) orelse unreachable;
    const out = arena.create(ValueNode) catch unreachable;
    out.* = .{ .tag = tag };
    switch (tag) {
        .boolean => out.boolean = o.get("value").?.bool,
        .char => out.char_code = @intCast(o.get("code").?.integer),
        .int => out.int = .{
            .type_code = @intCast(o.get("typeCode").?.integer),
            .signed = o.get("signed").?.bool,
            .width = @intCast(o.get("width").?.integer),
            .bits = parseHexBits(o.getPtr("bits").?, "bits") catch unreachable,
        },
        .float => out.float = .{
            .type_code = @intCast(o.get("typeCode").?.integer),
            .width = @intCast(o.get("width").?.integer),
            .bits = parseHexBits(o.getPtr("bits").?, "bits") catch unreachable,
        },
        .string, .value => out.string = if (o.get("value")) |sv| switch (sv) { .string => |s| s, .null => null, else => unreachable } else null,
        .null => {},
        .enum_ => out.enum_ = .{
            .type_node = parseTypeUnchecked(o.getPtr("type").?, 0, ctx),
            .underlying = std.enums.fromInt(Prim, @as(u8, @intCast(o.get("underlyingType").?.object.get("code").?.integer))) orelse unreachable,
            .value = parseValueUncheckedAt(o.getPtr("value").?, ctx, depth + 1),
        },
        .type => out.type_name = o.get("serializedName").?.string,
        .array => {
            const items_v = o.get("items").?.array.items;
            const items = arena.alloc(*ValueNode, items_v.len) catch unreachable;
            for (items_v, 0..) |*iv, i| items[i] = parseValueUncheckedAt(iv, ctx, depth + 1);
            out.items = items;
        },
        .boxed => {
            out.boxed_type = parseTypeUnchecked(o.getPtr("type").?, 0, ctx);
            out.boxed_value = parseValueUncheckedAt(o.getPtr("value").?, ctx, depth + 1);
        },
    }
    return out;
}

// ---------------------------------------------------------------------------
// Bundle: all IR records in identity-sorted assembly order.
// ---------------------------------------------------------------------------

pub const Bundle = struct {
    arena: std.mem.Allocator,
    manifest: *const Manifest,
    assemblies: []Assembly,
    records: []Record,
    source_to_bundle: []u32,
    bases: [][]u32,
    rows: [max_table][]?*const Record,
    method_owner: []u32,
    /// Context handed to every record, so the lazy accessors parse against
    /// this bundle instead of a process-wide variable.
    parse_ctx: *const ParseCtx,

    fn countByTableId(self: *const Bundle, table: u8) usize {
        var total: usize = 0;
        for (self.assemblies) |a| total += a.counts[table];
        return total;
    }

    /// Load a bundle from an IR directory given as a path.
    pub fn load(arena: std.mem.Allocator, io: std.Io, dir: []const u8) LoadError!Bundle {
        const handle = std.Io.Dir.cwd().openDir(io, dir, .{}) catch |err| {
            return fail("cannot open IR directory '{s}': {s}", .{ dir, @errorName(err) });
        };
        defer handle.close(io);
        return loadFrom(arena, io, handle, dir);
    }

    /// Load a bundle from an open IR directory.
    ///
    /// `label` is only used in diagnostics. The directory handle makes the
    /// loader usable from a temporary directory in a test, without having to
    /// move the process working directory.
    pub fn loadFrom(
        arena: std.mem.Allocator,
        io: std.Io,
        handle: std.Io.Dir,
        label: []const u8,
    ) LoadError!Bundle {
        const manifest_path = std.fmt.allocPrint(arena, "{s}/manifest.json", .{label}) catch return error.OutOfMemory;
        const manifest_bytes = handle.readFileAlloc(io, "manifest.json", arena, .unlimited) catch |err| {
            return fail("cannot read '{s}': {s}", .{ manifest_path, @errorName(err) });
        };
        var manifest = parseManifest(arena, manifest_bytes) catch |err| return err;

        std.mem.sort(Assembly, manifest.assemblies, {}, struct {
            fn lessThan(_: void, a: Assembly, b: Assembly) bool {
                return std.mem.lessThan(u8, a.identity_key, b.identity_key);
            }
        }.lessThan);
        const source_to_bundle = arena.alloc(u32, manifest.assemblies.len) catch return error.OutOfMemory;
        for (manifest.assemblies, 0..) |a, i| source_to_bundle[a.source_index] = @intCast(i);

        const counts = arena.alloc([max_table]u32, manifest.assemblies.len) catch return error.OutOfMemory;
        const declared = arena.alloc([max_table]u32, manifest.assemblies.len) catch return error.OutOfMemory;
        for (manifest.assemblies) |a| declared[a.source_index] = a.counts;
        for (counts) |*c| c.* = std.mem.zeroes([max_table]u32);

        const records_path = std.fmt.allocPrint(arena, "{s}/{s}", .{ label, manifest.records_file }) catch return error.OutOfMemory;
        const bytes = handle.readFileAlloc(io, manifest.records_file, arena, .unlimited) catch |err| {
            return fail("cannot read '{s}': {s}", .{ records_path, @errorName(err) });
        };
        var ctx = LoadCtx{
            .arena = arena,
            .manifest = &manifest,
            .counts = counts,
            .declared = declared,
            .format_version = manifest.format_version,
            .parse_ctx = undefined,
        };
        const parse_ctx = arena.create(ParseCtx) catch return error.OutOfMemory;
        parse_ctx.* = .{ .arena = arena, .format_version = manifest.format_version };
        ctx.parse_ctx = parse_ctx;
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        var line_no: u32 = 0;
        var last_key: u64 = std.math.maxInt(u64);
        var have_last = false;
        while (lines.next()) |raw_line| {
            line_no += 1;
            const line = std.mem.trimEnd(u8, raw_line, "\r");
            if (line.len == 0) {
                if (lines.peek() == null) break;
                return fail("records.jsonl line {d} is blank", .{line_no});
            }
            const where = std.fmt.allocPrint(arena, "records.jsonl:{d}", .{line_no}) catch return error.OutOfMemory;
            const parsed = std.json.parseFromSliceLeaky(Value, arena, line, .{ .allocate = .alloc_always, .parse_numbers = true }) catch {
                return fail("{s}: invalid JSON", .{where});
            };
            // Keep the root Value in the arena: Value.object is an inline union
            // member, so a pointer to a stack copy would dangle after this line.
            const stable = arena.create(Value) catch return error.OutOfMemory;
            stable.* = parsed;
            const rec = parseRecord(arena, stable, &ctx) catch |err| return err;
            const key = orderKey(rec.assembly, rec.table, rec.rid);
            if (ctx.seen.contains(key)) return fail("{s}: duplicate RID assembly={d} table={d} rid={d}", .{ rec.where, rec.assembly, rec.table, rec.rid });
            ctx.seen.put(arena, key, {}) catch return error.OutOfMemory;
            if (have_last and key < last_key) return fail("{s}: records are out of order", .{rec.where});
            last_key = key;
            have_last = true;
            ctx.counts[rec.assembly][rec.table] += 1;
            ctx.records.append(arena, rec) catch return error.OutOfMemory;
        }

        if (ctx.records.items.len != manifest.total_records) return fail("expected {d} records, found {d}", .{ manifest.total_records, ctx.records.items.len });
        for (manifest.assemblies, 0..) |a, i| {
            _ = i;
            var total: u32 = 0;
            for (a.tables) |t| {
                const actual = ctx.counts[a.source_index][t.table];
                if (actual != t.emitted) return fail("assembly '{s}' table {s}: expected {d} emitted records, found {d}", .{ a.name, t.name, t.emitted, actual });
                total += actual;
            }
            if (total != a.record_count) return fail("assembly '{s}': recordCount {d} does not match records", .{ a.name, a.record_count });
        }

        const records = ctx.records.toOwnedSlice(arena) catch return error.OutOfMemory;
        var bundle: Bundle = .{
            .arena = arena,
            .manifest = &manifest,
            .assemblies = manifest.assemblies,
            .records = records,
            .source_to_bundle = source_to_bundle,
            .bases = arena.alloc([]u32, manifest.assemblies.len) catch return error.OutOfMemory,
            .rows = undefined,
            .method_owner = &.{},
            .parse_ctx = parse_ctx,
        };
        for (bundle.bases, 0..) |*base, a| {
            base.* = arena.alloc(u32, max_table) catch return error.OutOfMemory;
            @memset(base.*, 0);
            if (a > 0) {
                for (0..max_table) |t| base.*[t] = bundle.bases[a - 1][t] + bundle.assemblies[a - 1].counts[t];
            }
        }
        for (0..max_table) |t| bundle.rows[t] = arena.alloc(?*const Record, bundle.countByTableId(@intCast(t))) catch return error.OutOfMemory;
        for (0..max_table) |t| @memset(bundle.rows[t], null);
        for (records) |*rec| {
            const gid = bundle.global(rec.table, rec.assembly, rec.rid);
            bundle.rows[rec.table][gid] = rec;
        }
        for (bundle.rows) |table_rows| {
            for (table_rows) |slot| if (slot == null) return fail("IR row table has an unpopulated global id", .{});
        }
        try bundle.buildMethodOwners();
        return bundle;
    }

    fn buildMethodOwners(self: *Bundle) LoadError!void {
        const n = self.count(.MethodDef);
        const owners = self.arena.alloc(u32, n) catch return error.OutOfMemory;
        @memset(owners, std.math.maxInt(u32));
        for (self.records) |*td| {
            if (td.kind != .TypeDef) continue;
            const range = td.range("methodRange");
            if (range.count == 0) continue;
            const owner = self.global(@intFromEnum(Table.TypeDef), td.assembly, td.rid);
            var r = range.start;
            while (r < range.start + range.count) : (r += 1) {
                const gid = self.methodRangeGlobal(td.assembly, r);
                if (gid < owners.len) owners[gid] = owner;
            }
        }
        self.method_owner = owners;
    }

    pub fn count(self: *const Bundle, table: Table) u32 {
        var total: u32 = 0;
        for (self.assemblies) |a| total += a.counts[@intFromEnum(table)];
        return total;
    }

    pub fn global(self: *const Bundle, table: u8, source_assembly: u32, rid: u32) u32 {
        const merged = self.source_to_bundle[source_assembly];
        return self.bases[merged][table] + rid - 1;
    }

    pub fn globalHandle(self: *const Bundle, h: Handle) ?u32 {
        if (h.rid == 0 or h.table >= max_table) return null;
        return self.global(h.table, h.assembly, h.rid);
    }

    pub fn row(self: *const Bundle, table: Table, gid: u32) *const Record {
        return self.rows[@intFromEnum(table)][gid] orelse @panic("IR global row id out of range");
    }

    pub fn recordAt(self: *const Bundle, table: Table, gid: u32) ?*const Record {
        if (gid >= self.rows[@intFromEnum(table)].len) return null;
        return self.rows[@intFromEnum(table)][gid];
    }

    pub fn assemblyOf(self: *const Bundle, table: Table, gid: u32) usize {
        for (self.assemblies, 0..) |a, i| {
            const start = self.bases[i][@intFromEnum(table)];
            if (gid < start + a.counts[@intFromEnum(table)]) return i;
        }
        @panic("IR global row id out of range");
    }

    pub fn localOf(self: *const Bundle, table: Table, gid: u32) u32 {
        const a = self.assemblyOf(table, gid);
        return gid - self.bases[a][@intFromEnum(table)];
    }

    pub fn methodRangeGlobal(self: *const Bundle, source_assembly: u32, start: u32) u32 {
        // Contract start values are ECMA RIDs (1-based); convert to 0-based global.
        return self.bases[self.source_to_bundle[source_assembly]][@intFromEnum(Table.MethodDef)] + start - 1;
    }

    pub fn fieldRangeGlobal(self: *const Bundle, source_assembly: u32, start: u32) u32 {
        return self.bases[self.source_to_bundle[source_assembly]][@intFromEnum(Table.Field)] + start - 1;
    }

    pub fn paramRangeGlobal(self: *const Bundle, source_assembly: u32, start: u32) u32 {
        return self.bases[self.source_to_bundle[source_assembly]][@intFromEnum(Table.Param)] + start - 1;
    }

    pub fn nameOfHandle(self: *const Bundle, h: Handle) Name {
        const gid = self.globalHandle(h) orelse return .{};
        return switch (h.table) {
            @intFromEnum(Table.TypeDef) => self.nameOfTypeDef(gid),
            @intFromEnum(Table.TypeRef) => self.nameOfTypeRef(gid, 0),
            @intFromEnum(Table.TypeSpec) => self.nameOfTypeSpec(gid, 0),
            else => .{},
        };
    }

    fn nameOfTypeDef(self: *const Bundle, gid: u32) Name {
        const r = self.row(.TypeDef, gid);
        return .{ .ns = r.str("namespace"), .name = r.str("name") };
    }

    fn nameOfTypeRef(self: *const Bundle, gid: u32, depth: u32) Name {
        if (depth > 32) return .{};
        const r = self.row(.TypeRef, gid);
        const scope = r.handle("resolutionScope");
        if (scope.table == @intFromEnum(Table.TypeRef)) {
            if (self.globalHandle(scope)) |pid| {
                const parent = self.nameOfTypeRef(pid, depth + 1);
                const joined = std.fmt.allocPrint(self.arena, "{s}.{s}", .{ parent.name, r.str("name") }) catch return .{};
                return .{ .ns = parent.ns, .name = joined };
            }
        }
        return .{ .ns = r.str("namespace"), .name = r.str("name") };
    }

    fn nameOfTypeSpec(self: *const Bundle, gid: u32, depth: u32) Name {
        if (depth > 8) return .{};
        const r = self.row(.TypeSpec, gid);
        const t = r.typeNode("signature");
        const n = namedOf(t) orelse return .{};
        return self.nameOfHandle(n.handle);
    }

    pub fn nameOfType(self: *const Bundle, t: *const Type) Name {
        return switch (t.*) {
            .typedef, .typeref, .typespec => self.nameOfHandle(namedOf(t).?.handle),
            .genericInst => self.nameOfType(t.genericInst.generic),
            .modified => self.nameOfType(t.modified.unmodified),
            .pinned => self.nameOfType(t.pinned),
            .systemType => .{ .ns = "System", .name = "Type" },
            else => .{},
        };
    }

pub fn isConstModifier(self: *const Bundle, h: Handle) bool {
        if (h.table != @intFromEnum(Table.TypeDef) and h.table != @intFromEnum(Table.TypeRef)) return false;
        if (h.assembly >= self.source_to_bundle.len) return false;
        const n = self.nameOfHandle(h);
        return n.is("System.Runtime.CompilerServices", "IsConst");
    }

    pub fn buildAttrs(self: *const Bundle) LoadError!AttrMap {
        var map: AttrMap = .{};
        const arena = self.arena;
        const parse_ctx = self.parse_ctx;
        for (self.records) |*r| {
            if (r.kind != .CustomAttribute) continue;
            map.total += 1;
            const ctor = r.handle("constructor");
            const owner = self.attrOwner(ctor, 0);
            if (owner.name.len == 0) continue;
            const simple = if (std.mem.endsWith(u8, owner.name, "Attribute")) owner.name[0 .. owner.name.len - "Attribute".len] else owner.name;
            const value_v = r.obj.getPtr("value") orelse continue;
            const value_o = asObject(value_v, r.where) catch continue;
            const fixed_v = value_o.getPtr("fixedArguments") orelse continue;
            const named_v = value_o.getPtr("namedArguments") orelse continue;
            const fixed_items = fixed_v.array.items;
            const named_items = named_v.array.items;
            const fixed = arena.alloc(AttrValue, fixed_items.len) catch return error.OutOfMemory;
            for (fixed_items, 0..) |*fv, i| {
                const fo = &fv.object;
                const declared = parseTypeUnchecked(fo.getPtr("type").?, r.assembly, parse_ctx);
                fixed[i] = self.attrValue(fo.getPtr("value").?, declared, parse_ctx);
            }
            const named = arena.alloc(NamedArg, named_items.len) catch return error.OutOfMemory;
            for (named_items, 0..) |*nv, i| {
                const no = &nv.object;
                const declared = parseTypeUnchecked(no.getPtr("type").?, r.assembly, parse_ctx);
                named[i] = .{
                    .name = no.get("name").?.string,
                    .value = self.attrValue(no.getPtr("value").?, declared, parse_ctx),
                };
            }
            const parent = r.handle("parent");
            const parent_global = self.globalHandle(parent) orelse {
                map.failed += 1;
                continue;
            };
            const key = parentKey(parent.table, parent_global);
            const gop = map.map.getOrPut(arena, key) catch return error.OutOfMemory;
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            gop.value_ptr.append(arena, .{ .ns = owner.ns, .simple = simple, .fixed = fixed, .named = named }) catch return error.OutOfMemory;
        }
        return map;
    }

    fn attrOwner(self: *const Bundle, h: Handle, depth: u32) Name {
        if (depth > 8) return .{};
        const gid = self.globalHandle(h) orelse return .{};
        return switch (h.table) {
            @intFromEnum(Table.MemberRef) => self.nameOfHandle(self.row(.MemberRef, gid).handle("parent")),
            @intFromEnum(Table.MethodDef) => blk: {
                const owner = self.method_owner[gid];
                break :blk if (owner == std.math.maxInt(u32)) .{} else self.nameOfTypeDef(owner);
            },
            @intFromEnum(Table.MethodSpec) => self.attrOwner(self.row(.MethodSpec, gid).handle("method"), depth + 1),
            else => .{},
        };
    }

    fn attrValue(self: *const Bundle, v: *const Value, declared: *Type, parse_ctx: *const ParseCtx) AttrValue {
        _ = self;
        const node = parseValueUnchecked(v, parse_ctx);
        return valueToAttr(node, declared);
    }
};

fn valueToAttr(v: *const ValueNode, declared: *const Type) AttrValue {
    return valueToAttrAt(v, declared, 0);
}

/// Flatten a value node into the scalar attribute value it carries.
///
/// A `boxed`, `enum` or `array` value holds another value, so this walks the
/// same tree the parsers walked. The depth is bounded for the same reason:
/// the tree was validated to that depth, and the walk must not be able to
/// exceed it.
fn valueToAttrAt(v: *const ValueNode, declared: *const Type, depth: u32) AttrValue {
    if (depth > max_nesting_depth) return .{ .uint = 0 };
    switch (v.tag) {
        .boxed => return if (v.boxed_value) |inner| valueToAttrAt(inner, v.boxed_type orelse declared, depth + 1) else .{ .uint = 0 },
        .enum_ => return valueToAttrAt(v.enum_.?.value, declared, depth + 1),
        .array => return if (v.items.len > 0) valueToAttrAt(v.items[0], declared, depth + 1) else .{ .uint = 0 },
        .boolean => return .{ .bool_ = v.boolean },
        .char => return .{ .uint = v.char_code },
        .string, .value => return .{ .string = v.string },
        .type => return .{ .string = v.type_name },
        .null => return .{ .string = null },
        .float => return .{ .uint = @truncate(v.float.bits) },
        .int => {
            const int = v.int;
            const signed = int.signed or primIsSigned(declaredPrim(declared));
            if (int.width <= 64) {
                const mask: u128 = if (int.width == 64) std.math.maxInt(u64) else (@as(u128, 1) << @intCast(int.width)) - 1;
                const raw: u64 = @truncate(int.bits & mask);
                if (!signed) return .{ .uint = raw };
                if (int.width == 64) return .{ .int = @bitCast(raw) };
                const shift: u6 = @intCast(64 - int.width);
                const extended: i64 = @bitCast(raw << shift);
                return .{ .int = extended >> shift };
            }
            return .{ .uint = @truncate(int.bits) };
        },
    }
}

fn declaredPrim(t: ?*const Type) ?Prim {
    const p = t orelse return null;
    return switch (p.*) {
        .primitive => |pr| std.enums.fromInt(Prim, pr.code),
        .modified => declaredPrim(p.modified.unmodified),
        .pinned => declaredPrim(p.pinned),
        else => null,
    };
}

fn primIsSigned(p: ?Prim) bool {
    return switch (p orelse return false) {
        .i1, .i2, .i4, .i8, .intptr => true,
        else => false,
    };
}

test "modified types retain named identity and only compiler const modifiers unwrap as const" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const modifier_type = try arena.create(Type);
    modifier_type.* = .{ .typeref = .{
        .handle = .{ .table = @intFromEnum(Table.TypeRef), .rid = 7, .assembly = 3 },
        .raw_type_kind = "18",
    } };
    const inner = try arena.create(Type);
    inner.* = prim(.i4);
    const manifest = try arena.create(Manifest);
    manifest.* = .{ .format_version = 2, .schema_version = 2, .records_file = "records.jsonl", .assemblies = &.{}, .total_records = 0 };
    const rows = try arena.create([max_table][]?*const Record);
    for (rows) |*row| row.* = &.{};
    const type_ref_obj = try arena.create(ObjectMap);
    type_ref_obj.* = .{};
    try type_ref_obj.put(arena, "namespace", .{ .string = "System.Runtime.CompilerServices" });
    try type_ref_obj.put(arena, "name", .{ .string = "IsConst" });
    try type_ref_obj.put(arena, "resolutionScope", .null);
    const parse_ctx = try arena.create(ParseCtx);
    parse_ctx.* = .{ .arena = arena, .format_version = 2 };
    const type_ref_record = try arena.create(Record);
    type_ref_record.* = .{
        .kind = .TypeRef,
        .table = 1,
        .assembly = 3,
        .rid = 7,
        .obj = type_ref_obj,
        .where = "test TypeRef",
        .ctx = parse_ctx,
    };
    const type_ref_rows = try arena.alloc(?*const Record, 7);
    @memset(type_ref_rows, null);
    type_ref_rows[6] = type_ref_record;
    rows[1] = type_ref_rows;
    const bundle = try arena.create(Bundle);
    const source_to_bundle = try arena.alloc(u32, 4);
    source_to_bundle[3] = 0;
    const bases = try arena.alloc([]u32, 1);
    bases[0] = try arena.alloc(u32, max_table);
    @memset(bases[0], 0);
    bundle.* = .{
        .arena = arena, .manifest = manifest, .assemblies = &.{}, .records = &.{},
        .source_to_bundle = source_to_bundle, .bases = bases, .rows = rows.*, .method_owner = &.{},
        .parse_ctx = parse_ctx,
    };

    const modified = try arena.create(Type);
    modified.* = .{ .modified = .{ .required = false, .modifier = modifier_type, .unmodified = inner } };

    try std.testing.expectEqual(@as(u32, 3), modified.modified.modifier.typeref.handle.assembly);
    try std.testing.expectEqual(@as(u32, 7), modified.modified.modifier.typeref.handle.rid);
    try std.testing.expect(bundle.isConstModifier(modified.modified.modifier.typeref.handle));
    const unwrapped = unwrapConst(modified, bundle);
    try std.testing.expect(unwrapped.const_);
    try std.testing.expectEqual(inner, unwrapped.inner);

    try type_ref_obj.put(arena, "namespace", .{ .string = "Contoso" });
    const arbitrary = unwrapConst(modified, bundle);
    try std.testing.expect(!arbitrary.const_);
    try type_ref_obj.put(arena, "namespace", .{ .string = "System.Runtime.CompilerServices" });
    try type_ref_obj.put(arena, "name", .{ .string = "IsVolatile" });
    const volatile_result = unwrapConst(modified, bundle);
    try std.testing.expect(!volatile_result.const_);
}

// Loading two bundles in one process must not let one bundle's records
// answer questions about the other.
//
// The loader used to publish the loaded bundle in a process-wide variable,
// which made a second load silently reinterpret the first bundle's records.
test "two loaded bundles stay independent" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const Fixture = struct {
        fn build(self_arena: std.mem.Allocator, namespace: []const u8, name: []const u8) !*Bundle {
            const manifest = try self_arena.create(Manifest);
            manifest.* = .{ .format_version = 2, .schema_version = 2, .records_file = "records.jsonl", .assemblies = &.{}, .total_records = 0 };
            const rows = try self_arena.create([max_table][]?*const Record);
            for (rows) |*row| row.* = &.{};
            const obj = try self_arena.create(ObjectMap);
            obj.* = .{};
            try obj.put(self_arena, "namespace", .{ .string = namespace });
            try obj.put(self_arena, "name", .{ .string = name });
            try obj.put(self_arena, "resolutionScope", .null);
            const parse_ctx = try self_arena.create(ParseCtx);
            parse_ctx.* = .{ .arena = self_arena, .format_version = 2 };
            const record = try self_arena.create(Record);
            record.* = .{
                .kind = .TypeRef,
                .table = 1,
                .assembly = 3,
                .rid = 7,
                .obj = obj,
                .where = "test TypeRef",
                .ctx = parse_ctx,
            };
            const type_ref_rows = try self_arena.alloc(?*const Record, 7);
            @memset(type_ref_rows, null);
            type_ref_rows[6] = record;
            rows[1] = type_ref_rows;
            const bundle = try self_arena.create(Bundle);
            const source_to_bundle = try self_arena.alloc(u32, 4);
            source_to_bundle[3] = 0;
            const bases = try self_arena.alloc([]u32, 1);
            bases[0] = try self_arena.alloc(u32, max_table);
            @memset(bases[0], 0);
            bundle.* = .{
                .arena = self_arena, .manifest = manifest, .assemblies = &.{}, .records = &.{},
                .source_to_bundle = source_to_bundle, .bases = bases, .rows = rows.*, .method_owner = &.{},
                .parse_ctx = parse_ctx,
            };
            return bundle;
        }
    };

    const first = try Fixture.build(arena, "First.Namespace", "FirstType");
    const second = try Fixture.build(arena, "Second.Namespace", "SecondType");

    const first_name = first.nameOfHandle(.{ .table = @intFromEnum(Table.TypeRef), .rid = 7, .assembly = 3 });
    const second_name = second.nameOfHandle(.{ .table = @intFromEnum(Table.TypeRef), .rid = 7, .assembly = 3 });

    try std.testing.expectEqualStrings("First.Namespace", first_name.ns);
    try std.testing.expectEqualStrings("FirstType", first_name.name);
    try std.testing.expectEqualStrings("Second.Namespace", second_name.ns);
    try std.testing.expectEqualStrings("SecondType", second_name.name);
}

// ---------------------------------------------------------------------------
// Manifest parser: table-driven negative cases.
//
// The IR loader is the gate between the exporter and the generator. A shape
// that slips through here becomes a silent misinterpretation of the metadata
// downstream, so every rejection the parser promises is pinned by a test.
// ---------------------------------------------------------------------------

/// A minimal valid v2 manifest, used as the base for the negative cases.
const valid_manifest_json =
    \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl",
    \\"assemblies":[],"totals":{"records":0,"byTable":[]}}
;

test "manifest parser accepts a minimal valid v2 manifest" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = try parseManifest(arena, valid_manifest_json);
    try std.testing.expectEqual(@as(u32, 2), parsed.schema_version);
    try std.testing.expectEqual(@as(u32, 2), parsed.format_version);
    try std.testing.expectEqualStrings("records.jsonl", parsed.records_file);
    try std.testing.expectEqual(@as(u32, 0), parsed.total_records);
}

test "manifest parser rejects malformed shapes" {
    const cases = [_]struct { name: []const u8, json: []const u8 }{
        .{
            .name = "not JSON",
            .json = "{",
        },
        .{
            .name = "root is not an object",
            .json = "[]",
        },
        .{
            .name = "wrong format marker",
            .json =
            \\{"format":"something-else","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "schemaVersion without formatVersion",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"recordsFile":"records.jsonl","assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "schemaVersion and formatVersion disagree",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":1,"recordsFile":"records.jsonl","assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "unsupported schema version",
            .json =
            \\{"format":"winmd-ir","schemaVersion":3,"formatVersion":3,"recordsFile":"records.jsonl","assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "missing recordsFile",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "empty recordsFile",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"","assemblies":[],"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "missing assemblies",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "missing totals",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","assemblies":[]}
            ,
        },
        .{
            .name = "assemblies is not an array",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","assemblies":{},"totals":{"records":0,"byTable":[]}}
            ,
        },
        .{
            .name = "unknown root property",
            .json =
            \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","assemblies":[],"totals":{"records":0,"byTable":[]},"surprise":1}
            ,
        },
    };

    for (cases) |c| {
        var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const result = parseManifest(arena, c.json);
        try std.testing.expectError(error.InvalidIr, result);
    }
}

test "manifest parser rejects an assembly whose index does not match its position" {
    const json =
        \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl",
        \\"assemblies":[{"index":7,"identityKey":"A","name":"N","version":"1.0.0.0","culture":null,
        \\"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256",
        \\"path":"a.winmd","fileSize":10,"sha256":"00","recordCount":0,
        \\"module":{"name":"a.dll","generation":0,"mvid":"m","generationId":"g","baseGenerationId":"b"},
        \\"tables":[]}],"totals":{"records":0,"byTable":[]}}
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectError(error.InvalidIr, parseManifest(arena, json));
}

test "manifest parser rejects duplicate assembly identities" {
    const json =
        \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl",
        \\"assemblies":[
        \\{"index":0,"identityKey":"Same","name":"N","version":"1.0.0.0","culture":null,
        \\"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256",
        \\"path":"a.winmd","fileSize":10,"sha256":"00","recordCount":0,
        \\"module":{"name":"a.dll","generation":0,"mvid":"m","generationId":"g","baseGenerationId":"b"},
        \\"tables":[]},
        \\{"index":1,"identityKey":"Same","name":"N","version":"1.0.0.0","culture":null,
        \\"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256",
        \\"path":"b.winmd","fileSize":10,"sha256":"00","recordCount":0,
        \\"module":{"name":"b.dll","generation":0,"mvid":"m","generationId":"g","baseGenerationId":"b"},
        \\"tables":[]}],
        \\"totals":{"records":0,"byTable":[]}}
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectError(error.InvalidIr, parseManifest(arena, json));
}

test "manifest parser rejects an unknown property inside an assembly" {
    const json =
        \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl",
        \\"assemblies":[{"index":0,"identityKey":"A","name":"N","version":"1.0.0.0","culture":null,
        \\"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256",
        \\"path":"a.winmd","fileSize":10,"sha256":"00","recordCount":0,
        \\"module":{"name":"a.dll","generation":0,"mvid":"m","generationId":"g","baseGenerationId":"b"},
        \\"tables":[],"surprise":true}],"totals":{"records":0,"byTable":[]}}
    ;
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectError(error.InvalidIr, parseManifest(arena, json));
}

// The JSON Schema requires every field of the `module` object and rejects
// anything else. The loader has to accept exactly the same set, or the two
// halves of the IR contract disagree about what a valid manifest is.
test "manifest parser requires the module fields the schema requires" {
    const cases = [_]struct { name: []const u8, module: []const u8 }{
        .{
            .name = "module without a name",
            .module = "{\"generation\":0,\"mvid\":\"m\",\"generationId\":\"g\",\"baseGenerationId\":\"b\"}",
        },
        .{
            .name = "module without a generation",
            .module = "{\"name\":\"a.dll\",\"mvid\":\"m\",\"generationId\":\"g\",\"baseGenerationId\":\"b\"}",
        },
        .{
            .name = "module without an mvid",
            .module = "{\"name\":\"a.dll\",\"generation\":0,\"generationId\":\"g\",\"baseGenerationId\":\"b\"}",
        },
        .{
            .name = "module without a generationId",
            .module = "{\"name\":\"a.dll\",\"generation\":0,\"mvid\":\"m\",\"baseGenerationId\":\"b\"}",
        },
        .{
            .name = "module without a baseGenerationId",
            .module = "{\"name\":\"a.dll\",\"generation\":0,\"mvid\":\"m\",\"generationId\":\"g\"}",
        },
        .{
            .name = "module with a key the schema rejects",
            .module = "{\"name\":\"a.dll\",\"generation\":0,\"mvid\":\"m\",\"generationId\":\"g\",\"baseGenerationId\":\"b\",\"rid\":1}",
        },
    };

    for (cases) |c| {
        var json_arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer json_arena_state.deinit();
        const json = try std.fmt.allocPrint(json_arena_state.allocator(),
            \\{{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl",
            \\"assemblies":[{{"index":0,"identityKey":"A","name":"N","version":"1.0.0.0","culture":null,
            \\"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256",
            \\"path":"a.winmd","fileSize":10,"sha256":"00","recordCount":0,"module":{s},"tables":[]}}],
            \\"totals":{{"records":0,"byTable":[]}}}}
        , .{c.module});
        var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        try std.testing.expectError(error.InvalidIr, parseManifest(arena, json));
    }
}

// ---------------------------------------------------------------------------
// Record validation: table-driven negative cases.
//
// The strict loader is the only thing between a corrupt or hostile IR file and
// the generator. Every rejection it promises is pinned here, because a shape
// that slips through becomes a panic, an `@intCast` overflow or a silently
// misinterpreted declaration downstream.
// ---------------------------------------------------------------------------

/// A manifest with one assembly, used as the base for the record cases.
const one_assembly_manifest_json =
    \\{"format":"winmd-ir","schemaVersion":2,"formatVersion":2,"recordsFile":"records.jsonl","assemblies":[{"index":0,"identityKey":"A","name":"N","version":"1.0.0.0","culture":null,"publicKeyToken":null,"publicKeyHex":null,"flags":0,"hashAlgorithm":"sha256","path":"a.winmd","fileSize":10,"sha256":"00","recordCount":0,"module":{"name":"a.dll","generation":0,"mvid":"m","generationId":"g","baseGenerationId":"b"},"tables":[]}],"totals":{"records":0,"byTable":[]}}
;

/// Validate one IR record against a table layout.
///
/// The declared row counts are what the loader compares a record against, so
/// a test can state exactly which table the record is supposed to address.
/// `parseRecord` runs the same validation the bundle loader runs, so a case
/// that is rejected here is rejected by the loader too.
fn validateRecordJson(
    arena: std.mem.Allocator,
    json: []const u8,
    declared: [max_table]u32,
) (LoadError || std.mem.Allocator.Error)!Record {
    const parsed_manifest = try parseManifest(arena, one_assembly_manifest_json);
    const manifest = try arena.create(Manifest);
    manifest.* = parsed_manifest;

    const counts = try arena.alloc([max_table]u32, 1);
    @memset(counts, std.mem.zeroes([max_table]u32));
    const declared_rows = try arena.alloc([max_table]u32, 1);
    declared_rows[0] = declared;

    const parse_ctx = try arena.create(ParseCtx);
    parse_ctx.* = .{ .arena = arena, .format_version = 2 };

    var ctx = LoadCtx{
        .arena = arena,
        .manifest = manifest,
        .counts = counts,
        .declared = declared_rows,
        .format_version = 2,
        .parse_ctx = parse_ctx,
    };

    const value = std.json.parseFromSliceLeaky(Value, arena, json, .{
        .allocate = .alloc_always,
        .parse_numbers = true,
    }) catch return error.OutOfMemory;
    const stable = try arena.create(Value);
    stable.* = value;

    return parseRecord(arena, stable, &ctx);
}

/// A table layout with three Field rows and one row in every other table.
fn testTableLayout() [max_table]u32 {
    var declared: [max_table]u32 = std.mem.zeroes([max_table]u32);
    declared[@intFromEnum(Table.TypeDef)] = 1;
    declared[@intFromEnum(Table.Field)] = 3;
    declared[@intFromEnum(Table.MethodDef)] = 1;
    declared[@intFromEnum(Table.Param)] = 1;
    declared[@intFromEnum(Table.MemberRef)] = 1;
    declared[@intFromEnum(Table.Constant)] = 1;
    return declared;
}

test "record validation rejects a range that leaves the addressed table" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // The TypeDef declares a field range of 10 rows, but the assembly only
    // has 3 Field rows. The loader must reject it instead of reading rows of
    // another table.
    const records =
        \\{"kind":"TypeDef","table":2,"assembly":0,"rid":1,"name":"T","namespace":"N","attributes":0,"baseType":null,"fieldRange":{"start":1,"count":10},"methodRange":{"start":1,"count":0}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

test "record validation rejects a range whose start plus count overflows" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"TypeDef","table":2,"assembly":0,"rid":1,"name":"T","namespace":"N","attributes":0,"baseType":null,"fieldRange":{"start":4294967295,"count":10},"methodRange":{"start":1,"count":0}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

test "record validation rejects a non-empty range that starts at zero" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"TypeDef","table":2,"assembly":0,"rid":1,"name":"T","namespace":"N","attributes":0,"baseType":null,"fieldRange":{"start":0,"count":2},"methodRange":{"start":1,"count":0}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

test "record validation rejects an unknown signature kind" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"MemberRef","table":10,"assembly":0,"rid":1,"parent":null,"name":"M","signatureKind":"not-a-kind","signature":{"kind":"primitive","code":12,"name":"I4"}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

test "record validation rejects an out-of-range char code" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"Constant","table":11,"assembly":0,"rid":1,"parent":null,"typeCode":2,"typeName":"System.Char","value":{"kind":"char","code":70000,"value":"x"}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

test "record validation rejects a handle that points past the declared rows" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"TypeDef","table":2,"assembly":0,"rid":1,"name":"T","namespace":"N","attributes":0,"baseType":{"table":2,"rid":99},"fieldRange":{"start":1,"count":1},"methodRange":{"start":1,"count":0}}
    ;
    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}

// A range that fits must still be accepted, so the negative cases above prove
// the new bound check rejects exactly the broken ranges and nothing else.
test "record validation accepts a range that fits the addressed table" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const records =
        \\{"kind":"TypeDef","table":2,"assembly":0,"rid":1,"name":"T","namespace":"N","attributes":0,"baseType":null,"fieldRange":{"start":1,"count":3},"methodRange":{"start":1,"count":0}}
    ;
    const record = try validateRecordJson(arena, records, testTableLayout());
    try std.testing.expectEqual(@as(u32, 1), record.rid);
}

// A value node can nest as deeply as a type node, because `enum`, `boxed`
// and `array` values each hold another value. Without a depth limit a
// corrupt or hostile IR file makes the generator exhaust the stack instead of
// reporting a rejected input.
test "record validation rejects a value nested beyond the depth limit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // One `boxed` value per level, so the nesting is exactly the depth of the
    // generated JSON.
    var json = std.ArrayList(u8).empty;
    defer json.deinit(arena);
    const levels = max_nesting_depth + 8;
    for (0..levels) |_| {
        json.appendSlice(arena, "{\"kind\":\"boxed\",\"type\":{\"kind\":\"primitive\",\"code\":12,\"name\":\"I4\"},\"value\":") catch return error.OutOfMemory;
    }
    json.appendSlice(arena, "{\"kind\":\"null\"}") catch return error.OutOfMemory;
    for (0..levels) |_| {
        json.appendSlice(arena, "}") catch return error.OutOfMemory;
    }

    const records = try std.fmt.allocPrint(arena,
        \\{{"kind":"Constant","table":11,"assembly":0,"rid":1,"parent":null,"typeCode":2,"typeName":"System.Char","value":{s}}}
    , .{json.items});

    try std.testing.expectError(
        error.InvalidIr,
        validateRecordJson(arena, records, testTableLayout()),
    );
}
