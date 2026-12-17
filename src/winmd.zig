// SPDX-License-Identifier: ISC
//! Minimal ECMA-335 metadata reader for Windows winmd files.
//!
//! This module is implemented from the ECMA-335 binary format and is the only
//! parser used by win32zig. It reads PE metadata streams, the #~ tables stream,
//! heaps and compressed signature integers. Unsupported tables are decoded by
//! their row sizes so offsets stay correct.

const std = @import("std");

pub const MetadataError = error{Metadata};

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
    CustomAttr = 12,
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
    AssemblyProcessor = 33,
    AssemblyOs = 34,
    AssemblyRef = 35,
    AssemblyRefProcessor = 36,
    AssemblyRefOs = 37,
    File = 38,
    ExportedType = 39,
    ManifestResource = 40,
    NestedClass = 41,
    GenericParam = 42,
    MethodSpec = 43,
    GenericParamConstraint = 44,

    pub fn fromInt(int: anytype) ?Table {
        return switch (int) {
            0 => .Module,
            1 => .TypeRef,
            2 => .TypeDef,
            4 => .Field,
            6 => .MethodDef,
            8 => .Param,
            9 => .InterfaceImpl,
            10 => .MemberRef,
            11 => .Constant,
            12 => .CustomAttr,
            13 => .FieldMarshal,
            14 => .DeclSecurity,
            15 => .ClassLayout,
            16 => .FieldLayout,
            17 => .StandAloneSig,
            18 => .EventMap,
            20 => .Event,
            21 => .PropertyMap,
            23 => .Property,
            24 => .MethodSemantics,
            25 => .MethodImpl,
            26 => .ModuleRef,
            27 => .TypeSpec,
            28 => .ImplMap,
            29 => .FieldRva,
            32 => .Assembly,
            33 => .AssemblyProcessor,
            34 => .AssemblyOs,
            35 => .AssemblyRef,
            36 => .AssemblyRefProcessor,
            37 => .AssemblyRefOs,
            38 => .File,
            39 => .ExportedType,
            40 => .ManifestResource,
            41 => .NestedClass,
            42 => .GenericParam,
            43 => .MethodSpec,
            44 => .GenericParamConstraint,
            else => null,
        };
    }

    pub fn next(table: Table) ?Table {
        const all = std.meta.tags(Table);
        for (all, 0..) |t, i| {
            if (t == table) {
                if (i + 1 < all.len) return all[i + 1];
                return null;
            }
        }
        return null;
    }
};

pub fn ValuePerTable(comptime T: type) type {
    return struct {
        Module: T = 0,
        TypeRef: T = 0,
        TypeDef: T = 0,
        Field: T = 0,
        MethodDef: T = 0,
        Param: T = 0,
        InterfaceImpl: T = 0,
        MemberRef: T = 0,
        Constant: T = 0,
        CustomAttr: T = 0,
        FieldMarshal: T = 0,
        DeclSecurity: T = 0,
        ClassLayout: T = 0,
        FieldLayout: T = 0,
        StandAloneSig: T = 0,
        EventMap: T = 0,
        Event: T = 0,
        PropertyMap: T = 0,
        Property: T = 0,
        MethodSemantics: T = 0,
        MethodImpl: T = 0,
        ModuleRef: T = 0,
        TypeSpec: T = 0,
        ImplMap: T = 0,
        FieldRva: T = 0,
        Assembly: T = 0,
        AssemblyProcessor: T = 0,
        AssemblyOs: T = 0,
        AssemblyRef: T = 0,
        AssemblyRefProcessor: T = 0,
        AssemblyRefOs: T = 0,
        File: T = 0,
        ExportedType: T = 0,
        ManifestResource: T = 0,
        NestedClass: T = 0,
        GenericParam: T = 0,
        MethodSpec: T = 0,
        GenericParamConstraint: T = 0,
    };
}

pub const RowRange = struct {
    start: u32,
    limit: u32,
    pub fn count(range: RowRange) u32 {
        std.debug.assert(range.start <= range.limit);
        return range.limit - range.start;
    }
};

pub fn OptionalIndex(comptime T: type) type {
    return packed struct(T) {
        value: T,
        pub fn fromIndex(index: T) OptionalIndex(T) {
            return .{ .value = index + 1 };
        }
        pub fn asIndex(self: OptionalIndex(T)) ?T {
            return if (self.value == 0) null else self.value - 1;
        }
    };
}

pub const StringHeapIndex = enum(u32) { _ };
pub const GuidHeapIndex = enum(u32) { _ };
pub const BlobHeapIndex = enum(u32) { _ };

pub const TypeTable = enum(u2) { TypeDef = 0, TypeRef = 1, TypeSpec = 2, invalid = 3 };
pub const ResolutionScopeTable = enum(u2) { Module = 0, ModuleRef = 1, AssemblyRef = 2, TypeRef = 3 };
pub const MemberRefParentTable = enum(u3) { TypeDef = 0, TypeRef = 1, ModuleRef = 2, MethodDef = 3, TypeSpec = 4 };
pub const MethodDefOrRefTable = enum(u1) { MethodDef = 0, MemberRef = 1 };
pub const MemberForwardedTable = enum(u1) { Field = 0, MethodDef = 1 };
pub const ConstantParentTable = enum(u2) { Field = 0, Param = 1, Property = 2 };
pub const CustomAttrMethodTable = enum(u3) { MethodDef = 2, MemberRef = 3 };
pub const CustomAttrParentTable = enum(u5) {
    MethodDef = 0,
    Field = 1,
    TypeRef = 2,
    TypeDef = 3,
    Param = 4,
    InterfaceImpl = 5,
    MemberRef = 6,
    Module = 7,
    Permission = 8,
    Property = 9,
    Event = 10,
    StandAloneSig = 11,
    ModuleRef = 12,
    TypeSpec = 13,
    Assembly = 14,
    AssemblyRef = 15,
    File = 16,
    ExportedType = 17,
    ManifestResource = 18,
    GenericParam = 19,
    GenericParamConstraint = 20,
    MethodSpec = 21,
};

pub const Type = packed struct(u32) {
    table: TypeTable,
    index: OptionalIndex(u30),
};
pub const ResolutionScope = packed struct(u32) {
    table: ResolutionScopeTable,
    index: OptionalIndex(u30),
};
pub const MemberRefParent = packed struct(u32) {
    table: MemberRefParentTable,
    index: OptionalIndex(u29),
};
pub const ConstantParent = packed struct(u32) {
    table: ConstantParentTable,
    index: OptionalIndex(u30),
};
pub const CustomAttrMethod = packed struct(u32) {
    table: CustomAttrMethodTable,
    index: OptionalIndex(u29),
};
pub const CustomAttrParent = packed struct(u32) {
    table: CustomAttrParentTable,
    index: OptionalIndex(u27),
};
pub const MemberForwarded = packed struct(u32) {
    table: MemberForwardedTable,
    index: OptionalIndex(u31),
};

pub const FieldAccessBits = enum(u3) { private_scope = 0, private = 1, family_and_assembly = 2, assembly = 3, family = 4, family_or_assembly = 5, public = 6, invalid = 7 };
pub const FieldAttributes = packed struct(u32) {
    access: FieldAccessBits,
    reserved3: bool = false,
    static: bool,
    init_only: bool = false,
    literal: bool = false,
    not_serialized: bool = false,
    has_field_rva: bool = false,
    special_name: bool = false,
    rt_special_name: bool = false,
    reserved_11: bool = false,
    has_field_marshal: bool = false,
    pinvoke_impl: bool = false,
    reserved_14: bool = false,
    has_default: bool = false,
    padding: u16 = 0,
};
pub const Visibility = enum(u3) { not_public = 0, public = 1, nested_public = 2, nested_private = 3, nested_family = 4, nested_assembly = 5, nested_family_and_assembly = 6, nested_family_or_assembly = 7 };
pub const Layout = enum(u2) { auto = 0, sequential = 1, explicit = 2, invalid = 3 };
pub const StringFormat = enum(u2) { ansi = 0, unicode = 1, auto = 2, custom = 3 };
pub const TypeAttributes = packed struct(u32) {
    visibility: Visibility,
    layout: Layout,
    interface: bool,
    reserved0: bool,
    abstract: bool,
    sealed: bool,
    reserved1: bool,
    special_name: bool,
    rt_special_name: bool,
    import: bool,
    serializable: bool,
    reserved2: u2,
    format: StringFormat,
    has_security: bool,
    reserved3: u2,
    is_type_forwarder: bool,
    custom_format: u2,
    before_field_init: bool,
    reserved4: u7,
};
pub const MethodAccessBits = enum(u3) { compiler_controlled = 0, private = 1, family_and_assembly = 2, assembly = 3, family = 4, family_or_assembly = 5, public = 6, invalid = 7 };
pub const MethodAttributes = packed struct(u32) {
    access: MethodAccessBits,
    unmanaged_export: bool,
    static: bool,
    final: bool,
    virtual: bool,
    hide_by_sig: bool,
    new_slot: bool,
    strict: bool,
    abstract: bool,
    special_name: bool,
    rt_special_name: bool,
    pinvoke_impl: bool,
    has_security: bool,
    require_sec_object: bool,
    padding: u16 = 0,
};
pub const ParamAttributes = packed struct(u32) {
    in: bool,
    out: bool,
    reserved_2: u2 = 0,
    optional: bool,
    reserved_5: u7 = 0,
    has_default: bool,
    has_field_marshal: bool,
    reserved_14: u2 = 0,
    padding: u16 = 0,
};
pub const MethodImplAttributes = packed struct(u32) {
    code_type: u2,
    unmanaged: bool,
    no_inlining: bool,
    forward_ref: bool,
    synchronized: bool,
    no_optimization: bool,
    preserve_sig: bool,
    aggressive_inlining: bool,
    reserved_9: u3 = 0,
    internal_call: bool,
    reserved_13: u3 = 0,
    padding: u16 = 0,
};
pub const CallConv = enum(u3) { platform_api = 0, cdecl = 1, stdcall = 2, thiscall = 3, fastcall = 4, reserved_5 = 5, reserved_6 = 6, reserved_7 = 7 };
pub const PInvokeAttributes = packed struct(u32) {
    no_mangle: bool,
    char_set: u2,
    reserved_3: bool,
    best_fit: u2,
    supports_last_error: bool,
    reserved_7: bool,
    call_conv: CallConv,
    reserved_10: u5 = 0,
    padding: u16 = 0,
};

const row = struct {
    const Module = struct { generation: u32, name: StringHeapIndex, mvid: GuidHeapIndex, enc_id: GuidHeapIndex, enc_base_id: GuidHeapIndex };
    const TypeRef = struct { resolution_scope: ResolutionScope, name: StringHeapIndex, namespace: StringHeapIndex };
    const TypeDef = struct { attributes: TypeAttributes, name: StringHeapIndex, namespace: StringHeapIndex, extends: Type, fields: OptionalIndex(u32), methods: OptionalIndex(u32) };
    const Field = struct { attributes: FieldAttributes, name: StringHeapIndex, signature: BlobHeapIndex };
    const MethodDef = struct { rva: u32, impl_flags: MethodImplAttributes, attributes: MethodAttributes, name: StringHeapIndex, signature: BlobHeapIndex, params: OptionalIndex(u32) };
    const Param = struct { attributes: ParamAttributes, sequence: u32, name: StringHeapIndex };
    const InterfaceImpl = struct { class: OptionalIndex(u32), interface: Type };
    const MemberRef = struct { parent: MemberRefParent, name: StringHeapIndex, signature: BlobHeapIndex };
    const Constant = struct { type: u32, parent: ConstantParent, value: BlobHeapIndex };
    const CustomAttr = struct { parent: CustomAttrParent, method: CustomAttrMethod, value: BlobHeapIndex };
    const FieldMarshal = struct { parent: u32, native_type: BlobHeapIndex };
    const DeclSecurity = struct { action: u32, parent: u32, permission_set: BlobHeapIndex };
    const ClassLayout = struct { packing_size: u32, class_size: u32, parent: OptionalIndex(u32) };
    const FieldLayout = struct { offset: u32, field: OptionalIndex(u32) };
    const StandAloneSig = struct { signature: BlobHeapIndex };
    const EventMap = struct { parent: OptionalIndex(u32), event_list: OptionalIndex(u32) };
    const Event = struct { event_flags: u32, name: StringHeapIndex, event_type: Type };
    const PropertyMap = struct { parent: OptionalIndex(u32), property_list: OptionalIndex(u32) };
    const Property = struct { flags: u32, name: StringHeapIndex, type: BlobHeapIndex };
    const MethodSemantics = struct { semantics: u32, method: OptionalIndex(u32), association: u32 };
    const MethodImpl = struct { class: OptionalIndex(u32), method_body: u32, method_declaration: u32 };
    const ModuleRef = struct { name: StringHeapIndex };
    const TypeSpec = struct { signature: BlobHeapIndex };
    const ImplMap = struct { flags: PInvokeAttributes, member_forwarded: MemberForwarded, import_name: StringHeapIndex, import_scope: OptionalIndex(u32) };
    const FieldRva = struct { rva: u32, field: OptionalIndex(u32) };
    const Assembly = struct { hash_alg_id: u32, version: [4]u32, flags: u32, public_key: BlobHeapIndex, name: StringHeapIndex, culture: StringHeapIndex };
    const AssemblyProcessor = struct { processor: u32 };
    const AssemblyOs = struct { os_platform_id: u32, os_major_version: u32, os_minor_version: u32 };
    const AssemblyRef = struct { version: [4]u32, flags: u32, public_key_or_token: BlobHeapIndex, name: StringHeapIndex, culture: StringHeapIndex, hash_value: BlobHeapIndex };
    const AssemblyRefProcessor = struct { processor: u32, assembly_ref: OptionalIndex(u32) };
    const AssemblyRefOs = struct { os_platform_id: u32, os_major_version: u32, os_minor_version: u32, assembly_ref: OptionalIndex(u32) };
    const File = struct { flags: u32, name: StringHeapIndex, hash_value: BlobHeapIndex };
    const ExportedType = struct { flags: u32, type_def_id: u32, name: StringHeapIndex, namespace: StringHeapIndex, implementation: u32 };
    const ManifestResource = struct { offset: u32, flags: u32, name: StringHeapIndex, implementation: u32 };
    const NestedClass = struct { nested: OptionalIndex(u32), enclosing: OptionalIndex(u32) };
    const GenericParam = struct { number: u32, flags: u32, owner: u32, name: StringHeapIndex };
    const MethodSpec = struct { method: u32, instantiation: BlobHeapIndex };
    const GenericParamConstraint = struct { owner: OptionalIndex(u32), constraint: Type };
};

pub fn Row(table: Table) type {
    return @field(row, @tagName(table));
}

const Kind = enum { u16, u32, string, guid, blob, table, coded };
const Coded = struct { bits: u8, tables: []const u8, values: []const u8 };
const Column = struct {
    kind: Kind,
    table: Table = .Module,
    coded: Coded = .{ .bits = 0, .tables = "", .values = "" },
};

const coded_type_def_or_ref = Coded{ .bits = 2, .tables = &.{ 2, 1, 27 }, .values = &.{ 0, 1, 2 } };
const coded_has_constant = Coded{ .bits = 2, .tables = &.{ 4, 8, 23 }, .values = &.{ 0, 1, 2 } };
const coded_has_custom_attr = Coded{ .bits = 5, .tables = &.{ 6, 4, 1, 2, 8, 9, 10, 0, 23, 20, 17, 26, 27, 32, 35, 38, 39, 40, 42, 44, 43 }, .values = &.{ 0, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21 } };
const coded_has_field_marshal = Coded{ .bits = 1, .tables = &.{ 4, 8 }, .values = &.{ 0, 1 } };
const coded_has_decl_security = Coded{ .bits = 2, .tables = &.{ 2, 6, 32 }, .values = &.{ 0, 1, 2 } };
const coded_member_ref_parent = Coded{ .bits = 3, .tables = &.{ 2, 1, 26, 6, 27 }, .values = &.{ 0, 1, 2, 3, 4 } };
const coded_has_semantics = Coded{ .bits = 1, .tables = &.{ 20, 23 }, .values = &.{ 0, 1 } };
const coded_method_def_or_ref = Coded{ .bits = 1, .tables = &.{ 6, 10 }, .values = &.{ 0, 1 } };
const coded_member_forwarded = Coded{ .bits = 1, .tables = &.{ 4, 6 }, .values = &.{ 0, 1 } };
const coded_implementation = Coded{ .bits = 2, .tables = &.{ 38, 35, 39 }, .values = &.{ 0, 1, 2 } };
const coded_custom_attr_type = Coded{ .bits = 3, .tables = &.{ 0, 0, 6, 10, 0 }, .values = &.{ 0, 0, 2, 3, 0 } };
const coded_resolution_scope = Coded{ .bits = 2, .tables = &.{ 0, 26, 35, 1 }, .values = &.{ 0, 1, 2, 3 } };
const coded_type_or_method_def = Coded{ .bits = 1, .tables = &.{ 2, 6 }, .values = &.{ 0, 1 } };

const schemas = .{
    .Module = [_]Column{ .{ .kind = .u16 }, .{ .kind = .string }, .{ .kind = .guid }, .{ .kind = .guid }, .{ .kind = .guid } },
    .TypeRef = [_]Column{ .{ .kind = .coded, .coded = coded_resolution_scope }, .{ .kind = .string }, .{ .kind = .string } },
    .TypeDef = [_]Column{ .{ .kind = .u32 }, .{ .kind = .string }, .{ .kind = .string }, .{ .kind = .coded, .coded = coded_type_def_or_ref }, .{ .kind = .table, .table = .Field }, .{ .kind = .table, .table = .MethodDef } },
    .Field = [_]Column{ .{ .kind = .u16 }, .{ .kind = .string }, .{ .kind = .blob } },
    .MethodDef = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .string }, .{ .kind = .blob }, .{ .kind = .table, .table = .Param } },
    .Param = [_]Column{ .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .string } },
    .InterfaceImpl = [_]Column{ .{ .kind = .table, .table = .TypeDef }, .{ .kind = .coded, .coded = coded_type_def_or_ref } },
    .MemberRef = [_]Column{ .{ .kind = .coded, .coded = coded_member_ref_parent }, .{ .kind = .string }, .{ .kind = .blob } },
    .Constant = [_]Column{ .{ .kind = .u16 }, .{ .kind = .coded, .coded = coded_has_constant }, .{ .kind = .blob } },
    .CustomAttr = [_]Column{ .{ .kind = .coded, .coded = coded_has_custom_attr }, .{ .kind = .coded, .coded = coded_custom_attr_type }, .{ .kind = .blob } },
    .FieldMarshal = [_]Column{ .{ .kind = .coded, .coded = coded_has_field_marshal }, .{ .kind = .blob } },
    .DeclSecurity = [_]Column{ .{ .kind = .u16 }, .{ .kind = .coded, .coded = coded_has_decl_security }, .{ .kind = .blob } },
    .ClassLayout = [_]Column{ .{ .kind = .u16 }, .{ .kind = .u32 }, .{ .kind = .table, .table = .TypeDef } },
    .FieldLayout = [_]Column{ .{ .kind = .u32 }, .{ .kind = .table, .table = .Field } },
    .StandAloneSig = [_]Column{.{ .kind = .blob }},
    .EventMap = [_]Column{ .{ .kind = .table, .table = .TypeDef }, .{ .kind = .table, .table = .Event } },
    .Event = [_]Column{ .{ .kind = .u16 }, .{ .kind = .string }, .{ .kind = .coded, .coded = coded_type_def_or_ref } },
    .PropertyMap = [_]Column{ .{ .kind = .table, .table = .TypeDef }, .{ .kind = .table, .table = .Property } },
    .Property = [_]Column{ .{ .kind = .u16 }, .{ .kind = .string }, .{ .kind = .blob } },
    .MethodSemantics = [_]Column{ .{ .kind = .u16 }, .{ .kind = .table, .table = .MethodDef }, .{ .kind = .coded, .coded = coded_has_semantics } },
    .MethodImpl = [_]Column{ .{ .kind = .table, .table = .TypeDef }, .{ .kind = .coded, .coded = coded_method_def_or_ref }, .{ .kind = .coded, .coded = coded_method_def_or_ref } },
    .ModuleRef = [_]Column{.{ .kind = .string }},
    .TypeSpec = [_]Column{.{ .kind = .blob }},
    .ImplMap = [_]Column{ .{ .kind = .u16 }, .{ .kind = .coded, .coded = coded_member_forwarded }, .{ .kind = .string }, .{ .kind = .table, .table = .ModuleRef } },
    .FieldRva = [_]Column{ .{ .kind = .u32 }, .{ .kind = .table, .table = .Field } },
    .Assembly = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u32 }, .{ .kind = .blob }, .{ .kind = .string }, .{ .kind = .string } },
    .AssemblyProcessor = [_]Column{.{ .kind = .u32 }},
    .AssemblyOs = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u32 }, .{ .kind = .u32 } },
    .AssemblyRef = [_]Column{ .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .u32 }, .{ .kind = .blob }, .{ .kind = .string }, .{ .kind = .string }, .{ .kind = .blob } },
    .AssemblyRefProcessor = [_]Column{ .{ .kind = .u32 }, .{ .kind = .table, .table = .AssemblyRef } },
    .AssemblyRefOs = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u32 }, .{ .kind = .u32 }, .{ .kind = .table, .table = .AssemblyRef } },
    .File = [_]Column{ .{ .kind = .u32 }, .{ .kind = .string }, .{ .kind = .blob } },
    .ExportedType = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u32 }, .{ .kind = .string }, .{ .kind = .string }, .{ .kind = .coded, .coded = coded_implementation } },
    .ManifestResource = [_]Column{ .{ .kind = .u32 }, .{ .kind = .u32 }, .{ .kind = .string }, .{ .kind = .coded, .coded = coded_implementation } },
    .NestedClass = [_]Column{ .{ .kind = .table, .table = .TypeDef }, .{ .kind = .table, .table = .TypeDef } },
    .GenericParam = [_]Column{ .{ .kind = .u16 }, .{ .kind = .u16 }, .{ .kind = .coded, .coded = coded_type_or_method_def }, .{ .kind = .string } },
    .MethodSpec = [_]Column{ .{ .kind = .coded, .coded = coded_method_def_or_ref }, .{ .kind = .blob } },
    .GenericParamConstraint = [_]Column{ .{ .kind = .table, .table = .GenericParam }, .{ .kind = .coded, .coded = coded_type_def_or_ref } },
};

const HeapSizes = packed struct(u8) {
    strings: u1 = 0,
    guid: u1 = 0,
    blob: u1 = 0,
    reserved: u5 = 0,
};

pub const Tables = struct {
    mem: []const u8,
    row_counts: ValuePerTable(u32),
    offsets: ValuePerTable(u32),
    heap_sizes: HeapSizes = .{},

    fn columnWidth(self: *const Tables, comptime table: Table, col: Column) u8 {
        _ = table;
        return switch (col.kind) {
            .u16 => 2,
            .u32 => 4,
            .string => if (self.heap_sizes.strings == 1) 4 else 2,
            .guid => if (self.heap_sizes.guid == 1) 4 else 2,
            .blob => if (self.heap_sizes.blob == 1) 4 else 2,
            .table => blk: {
                const count: u32 = switch (col.table) {
                    inline else => |tag| @field(self.row_counts, @tagName(tag)),
                };
                break :blk if (count >= 65536) 4 else 2;
            },
            .coded => blk: {
                var max_rows: u32 = 0;
                for (col.coded.tables) |t| {
                    const tag = Table.fromInt(t) orelse continue;
                    const count: u32 = switch (tag) {
                        inline else => |t2| @field(self.row_counts, @tagName(t2)),
                    };
                    max_rows = @max(max_rows, count);
                }
                break :blk if (max_rows >= (@as(u32, 1) << @intCast(16 - col.coded.bits))) 4 else 2;
            },
        };
    }

    pub fn slice(self: *const Tables, table: Table) []const u8 {
        const start: u32 = switch (table) {
            inline else => |t| @field(self.offsets, @tagName(t)),
        };
        const end: u32 = if (table.next()) |t| switch (t) {
            inline else => |t2| @field(self.offsets, @tagName(t2)),
        } else @intCast(self.mem.len);
        return self.mem[start..end];
    }

    pub fn rowSize(self: *const Tables, comptime table: Table) usize {
        var n: usize = 0;
        inline for (@field(schemas, @tagName(table))) |col| n += self.columnWidth(table, col);
        return n;
    }

    pub fn row(self: *const Tables, comptime table: Table, index: usize) Row(table) {
        const data = self.slice(table);
        const size = self.rowSize(table);
        var pos = index * size;
        var result: Row(table) = undefined;
        inline for (@field(schemas, @tagName(table)), 0..) |col, i| {
            const name = @typeInfo(Row(table)).@"struct".field_names[i];
            const FT = @TypeOf(@field(result, name));
            const width = self.columnWidth(table, col);
            const raw: u32 = switch (width) {
                1 => data[pos],
                2 => std.mem.readInt(u16, data[pos..][0..2], .little),
                4 => std.mem.readInt(u32, data[pos..][0..4], .little),
                else => unreachable,
            };
            pos += width;
            @field(result, name) = switch (col.kind) {
                inline else => |k| convertField(FT, k, col, raw),
            };
        }
        return result;
    }

    pub fn typeDefRange(self: *const Tables, index: u32, kind: enum { fields, methods }) RowRange {
        std.debug.assert(index < self.row_counts.TypeDef);
        const first = self.row(.TypeDef, index);
        const start_opt = switch (kind) {
            .fields => first.fields,
            .methods => first.methods,
        };
        const start = start_opt.asIndex() orelse return .{ .start = 0, .limit = 0 };
        const total = switch (kind) {
            .fields => self.row_counts.Field,
            .methods => self.row_counts.MethodDef,
        };
        const limit = if (index + 1 == self.row_counts.TypeDef)
            total
        else blk: {
            const next = self.row(.TypeDef, index + 1);
            const next_opt = switch (kind) {
                .fields => next.fields,
                .methods => next.methods,
            };
            break :blk next_opt.asIndex() orelse total;
        };
        return .{ .start = start, .limit = limit };
    }

    pub fn methodParams(self: *const Tables, index: u32) RowRange {
        std.debug.assert(index < self.row_counts.MethodDef);
        const first = self.row(.MethodDef, index);
        const start = first.params.asIndex() orelse return .{ .start = 0, .limit = 0 };
        const limit = if (index + 1 == self.row_counts.MethodDef)
            self.row_counts.Param
        else
            self.row(.MethodDef, index + 1).params.asIndex() orelse self.row_counts.Param;
        return .{ .start = start, .limit = limit };
    }
};

fn convertField(comptime FT: type, comptime kind: Kind, col: Column, raw: u32) FT {
    return switch (kind) {
        .u16, .u32 => @bitCast(raw),
        .string, .guid, .blob => @enumFromInt(raw),
        .table => FT{ .value = @intCast(raw) },
        .coded => blk: {
            const bits: u5 = @intCast(col.coded.bits);
            const tag = @as(usize, raw & (@as(u32, 1) << bits) -% 1);
            const row_index = raw >> bits;
            const value: u32 = if (tag < col.coded.values.len) col.coded.values[tag] else 0;
            const TableT = @TypeOf(@field(@as(FT, undefined), "table"));
            const TagT = @TypeOf(@intFromEnum(@as(TableT, undefined)));
            break :blk FT{
                .table = @as(TableT, @enumFromInt(@as(TagT, @intCast(value)))),
                .index = .{ .value = @intCast(row_index) },
            };
        },
    };
}

pub const StreamRef = struct { offset: u32, size: u32 };
pub const Streams = struct {
    tables: ?StreamRef = null,
    strings: ?StreamRef = null,
    blob: ?StreamRef = null,
    guid: ?StreamRef = null,
};

const DosHeader = extern struct {
    magic: u16,
    cblp: u16,
    cp: u16,
    crlc: u16,
    cparhdr: u16,
    minalloc: u16,
    maxalloc: u16,
    ss: u16,
    sp: u16,
    csum: u16,
    ip: u16,
    cs: u16,
    lfarfc: u16,
    lrlba: u16,
    reserved: [4]u16,
    oemid: u16,
    oeminfo: u16,
    reserved2: [10]u16,
    lfanew: u32,
};

pub fn locateMetadata(err: *MetadataError, content: []const u8) MetadataError!u64 {
    _ = err;
    if (content.len < 0x40) return error.Metadata;
    const lfanew = std.mem.readInt(u32, content[0x3c..][0..4], .little);
    if (lfanew + 24 > content.len) return error.Metadata;
    if (!std.mem.eql(u8, content[lfanew..][0..4], "PE\x00\x00")) return error.Metadata;
    const section_count = std.mem.readInt(u16, content[lfanew + 6 ..][0..2], .little);
    const opt_size = std.mem.readInt(u16, content[lfanew + 20 ..][0..2], .little);
    const opt_off = lfanew + 24;
    if (opt_off + opt_size > content.len) return error.Metadata;
    const magic = std.mem.readInt(u16, content[opt_off..][0..2], .little);
    const dd_off: usize = if (magic == 0x10b) 96 else 112;
    if (opt_off + dd_off + 8 > content.len) return error.Metadata;
    const cor_rva = std.mem.readInt(u32, content[opt_off + dd_off + 8 * 14 ..][0..4], .little);
    const sec_off = opt_off + opt_size;
    if (sec_off + @as(usize, section_count) * 40 > content.len) return error.Metadata;
    var cor_file: ?u32 = null;
    var i: usize = 0;
    while (i < section_count) : (i += 1) {
        const h = sec_off + i * 40;
        const vsize = std.mem.readInt(u32, content[h + 8 ..][0..4], .little);
        const vaddr = std.mem.readInt(u32, content[h + 12 ..][0..4], .little);
        const raw_size = std.mem.readInt(u32, content[h + 16 ..][0..4], .little);
        const raw_ptr = std.mem.readInt(u32, content[h + 20 ..][0..4], .little);
        const span = @max(vsize, raw_size);
        if (cor_rva >= vaddr and cor_rva < vaddr + span) {
            cor_file = raw_ptr + (cor_rva - vaddr);
            break;
        }
    }
    const cf = cor_file orelse return error.Metadata;
    if (cf + 16 > content.len) return error.Metadata;
    const meta_rva = std.mem.readInt(u32, content[cf + 8 ..][0..4], .little);
    i = 0;
    while (i < section_count) : (i += 1) {
        const h = sec_off + i * 40;
        const vsize = std.mem.readInt(u32, content[h + 8 ..][0..4], .little);
        const vaddr = std.mem.readInt(u32, content[h + 12 ..][0..4], .little);
        const raw_size = std.mem.readInt(u32, content[h + 16 ..][0..4], .little);
        const raw_ptr = std.mem.readInt(u32, content[h + 20 ..][0..4], .little);
        const span = @max(vsize, raw_size);
        if (meta_rva >= vaddr and meta_rva < vaddr + span) return raw_ptr + (meta_rva - vaddr);
    }
    return error.Metadata;
}

pub fn parseStreams(err: *MetadataError, content: []const u8, meta_off: u64) MetadataError!Streams {
    _ = err;
    const base: usize = @intCast(meta_off);
    if (base + 20 > content.len) return error.Metadata;
    if (std.mem.readInt(u32, content[base..][0..4], .little) != 0x424A5342) return error.Metadata;
    const version_len = std.mem.readInt(u16, content[base + 12 ..][0..2], .little);
    var pos = base + 16 + version_len;
    pos = std.mem.alignForward(usize, pos, 4);
    if (pos + 4 > content.len) return error.Metadata;
    pos += 2; // metadata root flags
    const stream_count = std.mem.readInt(u16, content[pos..][0..2], .little);
    pos += 2;
    var result: Streams = .{};
    var n: usize = 0;
    while (n < stream_count) : (n += 1) {
        if (pos + 8 > content.len) return error.Metadata;
        const off = std.mem.readInt(u32, content[pos..][0..4], .little);
        const size = std.mem.readInt(u32, content[pos + 4 ..][0..4], .little);
        pos += 8;
        const name_start = pos;
        while (pos < content.len and content[pos] != 0) : (pos += 1) {}
        const name = content[name_start..pos];
        pos += 1;
        pos = std.mem.alignForward(usize, pos, 4);
        const ref: StreamRef = .{ .offset = off, .size = size };
        if (std.mem.eql(u8, name, "#~")) result.tables = ref else if (std.mem.eql(u8, name, "#Strings")) result.strings = ref else if (std.mem.eql(u8, name, "#Blob")) result.blob = ref else if (std.mem.eql(u8, name, "#GUID")) result.guid = ref;
    }
    return result;
}

pub fn parseTables(err: *MetadataError, content: []const u8, tables_off: u64) MetadataError!Tables {
    _ = err;
    @setEvalBranchQuota(100000);
    const base: usize = @intCast(tables_off);
    if (base + 24 > content.len) return error.Metadata;
    const heap_sizes: HeapSizes = @bitCast(content[base + 6]);
    const valid = std.mem.readInt(u64, content[base + 8 ..][0..8], .little);
    var pos = base + 24;
    var counts: ValuePerTable(u32) = .{};
    inline for (std.meta.tags(Table)) |t| {
        const num: u6 = @intCast(@intFromEnum(t));
        if ((valid & (@as(u64, 1) << num)) != 0) {
            if (pos + 4 > content.len) return error.Metadata;
            switch (t) {
                inline else => |t2| @field(counts, @tagName(t2)) = std.mem.readInt(u32, content[pos..][0..4], .little),
            }
            pos += 4;
        }
    }
    var result: Tables = .{
        .mem = content[pos..],
        .row_counts = counts,
        .offsets = .{},
        .heap_sizes = heap_sizes,
    };
    var acc: u32 = 0;
    inline for (std.meta.tags(Table)) |t| {
        switch (t) {
            inline else => |t2| {
                @field(result.offsets, @tagName(t2)) = acc;
                const count: u32 = @field(counts, @tagName(t2));
                acc += @intCast(result.rowSize(t2) * @as(usize, count));
            },
        }
    }
    return result;
}

pub fn getString(heap: ?[]const u8, index: StringHeapIndex) ?[]const u8 {
    const h = heap orelse return null;
    const start: usize = @intFromEnum(index);
    if (start >= h.len) return null;
    var end = start;
    while (end < h.len and h[end] != 0) : (end += 1) {}
    return h[start..end];
}

fn compressedLen(first: u8) usize {
    return if ((first & 0x80) == 0) 1 else if ((first & 0xc0) == 0x80) 2 else if ((first & 0xe0) == 0xc0) 4 else 0;
}

pub fn decodeSigUnsignedLen(first: u8) enum(usize) { one = 1, two = 2, four = 4 } {
    return switch (compressedLen(first)) {
        1 => .one,
        2 => .two,
        4 => .four,
        else => .one,
    };
}

pub fn decodeSigUnsigned(bytes: []const u8) u64 {
    if (bytes.len == 0) return 0;
    const len = compressedLen(bytes[0]);
    if (len == 0 or bytes.len < len) return 0;
    return switch (len) {
        1 => bytes[0],
        2 => (@as(u64, bytes[0] & 0x3f) << 8) | bytes[1],
        4 => (@as(u64, bytes[0] & 0x1f) << 24) | (@as(u64, bytes[1]) << 16) | (@as(u64, bytes[2]) << 8) | bytes[3],
        else => 0,
    };
}

pub fn getBlob(heap: ?[]const u8, index: BlobHeapIndex) ?[]const u8 {
    const h = heap orelse return null;
    const start: usize = @intFromEnum(index);
    if (start >= h.len) return null;
    const len_size = compressedLen(h[start]);
    if (len_size == 0 or start + len_size > h.len) return null;
    const len: usize = @intCast(decodeSigUnsigned(h[start..]));
    const content_start = start + len_size;
    if (content_start + len > h.len) return null;
    return h[content_start .. content_start + len];
}
