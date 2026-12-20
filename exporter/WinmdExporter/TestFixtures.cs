// SPDX-License-Identifier: ISC
using System.Reflection;
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Text.Json;

namespace WinmdExporter;

/// <summary>Synthetic winmd fixtures generated with System.Reflection.Metadata.MetadataBuilder for self-tests.</summary>
internal static class TestFixtures
{
    public const string AlphaFile = "Test.Alpha.winmd";
    public const string BetaFile = "Test.Beta.winmd";
    public const string ModuleOnlyFile = "TestZ.Module.winmd";
    public const string WinRtFile = "Test.WinRt.winmd";
    public static readonly byte[] BetaPublicKey = { 1, 2, 3, 4, 5, 6, 7, 8 };
    public static readonly Guid AlphaMvid = new("11111111-1111-1111-1111-111111111111");
    public static readonly Guid BetaMvid = new("44444444-4444-4444-4444-444444444444");
    public static readonly Guid ModuleOnlyMvid = new("55555555-5555-5555-5555-555555555555");
    public static readonly Guid WinRtMvid = new("66666666-6666-6666-6666-666666666666");

    // TypeDef rids in Test.Alpha.winmd.
    public const int TD_Module = 1;
    public const int TD_Color = 2;
    public const int TD_WideEnum = 3;
    public const int TD_ModReq = 4;
    public const int TD_ModOpt = 5;
    public const int TD_IMyInterface = 6;
    public const int TD_ISecond = 7;
    public const int TD_MyClass = 8;
    public const int TD_Pair = 9;
    public const int TD_GenericStruct = 10;
    public const int TD_Outer = 11;
    public const int TD_Inner = 12;
    public const int TD_Deep = 13;
    public const int TD_ExplicitStruct = 14;
    public const int TD_SeqClass = 15;
    public const int TD_EmptyType = 16;
    public const int TD_AllTypesAttribute = 17;
    public const int TD_IsConst = 18;
    public const int TD_NotConst = 19;

    // TypeRef rids in Test.Alpha.winmd.
    public const int TR_Object = 1;
    public const int TR_Enum = 2;
    public const int TR_ValueType = 3;
    public const int TR_Type = 4;
    public const int TR_CallingConvention = 5;
    public const int TR_ExternalEnum = 6;
    public const int TR_Outer = 7;
    public const int TR_Inner = 8;
    public const int TR_Deep = 9;
    public const int TR_Guid = 10;
    public const int TR_IsConst = 11;
    public const int TR_WrongIsConst = 12;
    public const int TR_NonCoreSystemType = 13;

    // AssemblyRef rids in Test.Alpha.winmd.
    public const int AR_NetStandard = 1;
    public const int AR_Beta = 2;
    public const int AR_Unsigned = 3;

    private sealed class ParamPlan
    {
        public ParameterAttributes Attributes;
        public string Name = "";
        public int Sequence;
    }

    private sealed class MethodPlan
    {
        public int TypeRid;
        public MethodAttributes Attributes;
        public MethodImplAttributes ImplAttributes;
        public string Name = "";
        public BlobHandle Signature;
        public List<ParamPlan> Params = new();
    }

    private sealed class FieldPlan
    {
        public int TypeRid;
        public FieldAttributes Attributes;
        public string Name = "";
        public BlobHandle Signature;
    }

    public static string WriteManifest(string dir, string manifestName, params string[] relativePaths)
    {
        var entries = new List<Dictionary<string, object>>();
        foreach (string rel in relativePaths)
        {
            string full = Path.Combine(dir, rel);
            byte[] bytes = File.ReadAllBytes(full);
            entries.Add(new Dictionary<string, object>
            {
                ["path"] = rel.Replace('\\', '/'),
                ["size"] = bytes.LongLength,
                ["sha256"] = Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant(),
            });
        }
        string path = Path.Combine(dir, manifestName);
        File.WriteAllText(path, JsonSerializer.Serialize(new Dictionary<string, object> { ["assemblies"] = entries }));
        return path;
    }

    public static void WritePe(MetadataBuilder metadata, string path, bool suppressValidation = false, BlobBuilder? mappedFieldData = null)
    {
        var pe = new ManagedPEBuilder(
            PEHeaderBuilder.CreateLibraryHeader(),
            new MetadataRootBuilder(metadata, "v4.0.30319", suppressValidation),
            ilStream: new BlobBuilder(),
            mappedFieldData: mappedFieldData ?? new BlobBuilder(),
            managedResources: new BlobBuilder(),
            nativeResources: null,
            debugDirectoryBuilder: null,
            strongNameSignatureSize: 0,
            entryPoint: default,
            flags: CorFlags.ILOnly,
            deterministicIdProvider: null);
        var image = new BlobBuilder();
        pe.Serialize(image);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var fs = File.Create(path);
        image.WriteContentTo(fs);
    }

    private static BlobHandle Blob(MetadataBuilder b, Action<BlobBuilder> write)
    {
        var bb = new BlobBuilder();
        write(bb);
        return b.GetOrAddBlob(bb);
    }

    private static void EncodeTD(BlobBuilder bb, int rid) => bb.WriteCompressedInteger((rid << 2) | 0);
    private static void EncodeTR(BlobBuilder bb, int rid) => bb.WriteCompressedInteger((rid << 2) | 1);
    private static void EncodeTS(BlobBuilder bb, int rid) => bb.WriteCompressedInteger((rid << 2) | 2);

    private static (ParameterAttributes, string, int) Ret() => (ParameterAttributes.None, "", 0);

    // ------------------------------------------------------------------ Test.Alpha.winmd

    public static void BuildAlpha(string path)
    {
        var b = new MetadataBuilder();
        var mod = b.AddModule(0, b.GetOrAddString(AlphaFile), b.GetOrAddGuid(AlphaMvid),
            b.GetOrAddGuid(new Guid("22222222-2222-2222-2222-222222222222")),
            b.GetOrAddGuid(new Guid("33333333-3333-3333-3333-333333333333")));
        var asm = b.AddAssembly(b.GetOrAddString("Test.Alpha"), new Version(1, 2, 3, 4), b.GetOrAddString(""),
            default, (AssemblyFlags)0, AssemblyHashAlgorithm.Sha1);

        var arNetStandard = b.AddAssemblyReference(b.GetOrAddString("netstandard"), new Version(2, 1, 0, 0),
            b.GetOrAddString(""), Blob(b, bb => bb.WriteBytes(new byte[] { 0xcc, 0x7b, 0x13, 0xff, 0xcd, 0x2d, 0xdd, 0x51 })),
            (AssemblyFlags)0, default);
        var arBeta = b.AddAssemblyReference(b.GetOrAddString("Test.Beta"), new Version(2, 0, 0, 0),
            b.GetOrAddString(""), b.GetOrAddBlob(BetaPublicKey), AssemblyFlags.PublicKey, default);
        var arUnsigned = b.AddAssemblyReference(b.GetOrAddString("Test.Unsigned"), new Version(9, 8, 7, 6),
            b.GetOrAddString("en-US"), default, (AssemblyFlags)0, Blob(b, bb => bb.WriteBytes(new byte[] { 1, 2, 3, 4 })));

        var mrKernel = b.AddModuleReference(b.GetOrAddString("Kernel32.dll"));
        var mrOther = b.AddModuleReference(b.GetOrAddString("Other.dll"));

        var trObj = b.AddTypeReference(arNetStandard, b.GetOrAddString("System"), b.GetOrAddString("Object"));
        var trEnum = b.AddTypeReference(arNetStandard, b.GetOrAddString("System"), b.GetOrAddString("Enum"));
        var trValueType = b.AddTypeReference(arNetStandard, b.GetOrAddString("System"), b.GetOrAddString("ValueType"));
        var trType = b.AddTypeReference(arNetStandard, b.GetOrAddString("System"), b.GetOrAddString("Type"));
        var trCallingConvention = b.AddTypeReference(arNetStandard, b.GetOrAddString("System.Runtime.InteropServices"), b.GetOrAddString("CallingConvention"));
        var trExternalEnum = b.AddTypeReference(arBeta, b.GetOrAddString("Test.Beta"), b.GetOrAddString("ExternalEnum"));
        var trOuter = b.AddTypeReference(mod, b.GetOrAddString("Test.Ns"), b.GetOrAddString("Outer"));
        var trInner = b.AddTypeReference(trOuter, b.GetOrAddString(""), b.GetOrAddString("Inner"));
        var trDeep = b.AddTypeReference(trInner, b.GetOrAddString(""), b.GetOrAddString("Deep"));
        var trGuid = b.AddTypeReference(arNetStandard, b.GetOrAddString("System"), b.GetOrAddString("Guid"));

        // TypeSpecs: generic inst (class), generic inst (valuetype), another valid generic inst,
        // multi-dimensional array, modified type. ECMA signatures never contain a TypeSpec handle
        // as a nested type argument, so a cycle cannot be followed by a conforming decoder.
        var ts1 = b.AddTypeSpecification(Blob(b, bb =>
        {
            bb.WriteByte(0x15); bb.WriteByte(0x12); EncodeTD(bb, TD_Pair); bb.WriteCompressedInteger(2); bb.WriteByte(0x08); bb.WriteByte(0x0E);
        }));
        var ts2 = b.AddTypeSpecification(Blob(b, bb =>
        {
            bb.WriteByte(0x15); bb.WriteByte(0x11); EncodeTD(bb, TD_GenericStruct); bb.WriteCompressedInteger(1); bb.WriteByte(0x08);
        }));
        var ts3 = b.AddTypeSpecification(Blob(b, bb =>
        {
            bb.WriteByte(0x15); bb.WriteByte(0x11); EncodeTD(bb, TD_GenericStruct); bb.WriteCompressedInteger(1); bb.WriteByte(0x0E);
        }));
        var ts4 = b.AddTypeSpecification(Blob(b, bb => bb.WriteBytes(new byte[] { 0x14, 0x08, 0x02, 0x00, 0x00 })));
        var ts5 = b.AddTypeSpecification(Blob(b, bb => bb.WriteBytes(new byte[] { 0x1F, 0x10, 0x0E })));
        _ = ts1; _ = ts2; _ = ts3; _ = ts4; _ = ts5;

        var afExtra = b.AddAssemblyFile(b.GetOrAddString("extra.netmodule"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0xaa, 0xbb, 0xcc })), true);
        var afData = b.AddAssemblyFile(b.GetOrAddString("data.bin"), default, false);
        var etForwarder = b.AddExportedType((TypeAttributes)(0x00200000 | 0x00000001),
            b.GetOrAddString("Test.Fwd"), b.GetOrAddString("ForwardedType"), arBeta, 0);
        var etNested = b.AddExportedType(TypeAttributes.NestedPublic,
            b.GetOrAddString(""), b.GetOrAddString("NestedForwarded"), etForwarder, 1);
        _ = afData; _ = etNested;
        // Added out of table order on purpose; the exporter must emit manifest resources sorted by RID.
        var resEmbedded = b.AddManifestResource(ManifestResourceAttributes.Public,
            b.GetOrAddString("Test.Res.Embedded"), default, 0);
        var resLinked = b.AddManifestResource(ManifestResourceAttributes.Public,
            b.GetOrAddString("Test.Res.Linked"), afExtra, 16);
        _ = resEmbedded; _ = resLinked;

        var trCompilerServices = b.AddTypeReference(arNetStandard, b.GetOrAddString("System.Runtime.CompilerServices"), b.GetOrAddString("IsConst"));
        var trWrongIsConst = b.AddTypeReference(arNetStandard, b.GetOrAddString("Contoso"), b.GetOrAddString("IsConst"));
        // Same namespace/name as the core-library System.Type TypeRef above, but scoped to the
        // non-whitelisted Test.Beta AssemblyRef; TR_NonCoreSystemType (rid 13, after every other
        // TypeRef so the existing TR_* rid constants are unaffected) must stay an ordinary type.
        var trNonCoreSystemType = b.AddTypeReference(arBeta, b.GetOrAddString("System"), b.GetOrAddString("Type"));
        _ = trCompilerServices; _ = trWrongIsConst; _ = trNonCoreSystemType;

        var tdInfo = new (TypeAttributes Attr, string Ns, string Name, EntityHandle Base)[TD_NotConst + 1];
        tdInfo[TD_Module] = (TypeAttributes.NotPublic, "", "<Module>", default);
        tdInfo[TD_Color] = (TypeAttributes.Public | TypeAttributes.Sealed, "Test.Ns", "Color", trEnum);
        tdInfo[TD_WideEnum] = (TypeAttributes.Public | TypeAttributes.Sealed, "Test.Ns", "WideEnum", trEnum);
        tdInfo[TD_ModReq] = (TypeAttributes.Public, "Test.Ns", "ModReq", trObj);
        tdInfo[TD_ModOpt] = (TypeAttributes.Public, "Test.Ns", "ModOpt", trObj);
        tdInfo[TD_IMyInterface] = (TypeAttributes.Public | TypeAttributes.Interface | TypeAttributes.Abstract, "Test.Ns", "IMyInterface", default);
        tdInfo[TD_ISecond] = (TypeAttributes.Public | TypeAttributes.Interface | TypeAttributes.Abstract, "Test.Ns", "ISecond", default);
        tdInfo[TD_MyClass] = (TypeAttributes.Public | TypeAttributes.BeforeFieldInit, "Test.Ns", "MyClass", trObj);
        tdInfo[TD_Pair] = (TypeAttributes.Public | TypeAttributes.BeforeFieldInit, "Test.Ns", "Pair`2", trObj);
        tdInfo[TD_GenericStruct] = (TypeAttributes.Public | TypeAttributes.Sealed | TypeAttributes.SequentialLayout, "Test.Ns", "GenericStruct`1", trValueType);
        tdInfo[TD_Outer] = (TypeAttributes.Public | TypeAttributes.BeforeFieldInit, "Test.Ns", "Outer", trObj);
        tdInfo[TD_Inner] = (TypeAttributes.NestedPublic, "", "Inner", trObj);
        tdInfo[TD_Deep] = (TypeAttributes.NestedPublic, "", "Deep", trObj);
        tdInfo[TD_ExplicitStruct] = (TypeAttributes.Public | TypeAttributes.Sealed | TypeAttributes.ExplicitLayout, "Test.Ns", "ExplicitStruct", trValueType);
        tdInfo[TD_SeqClass] = (TypeAttributes.Public | TypeAttributes.Sealed | TypeAttributes.SequentialLayout | TypeAttributes.BeforeFieldInit, "Test.Ns", "SeqClass", trObj);
        tdInfo[TD_EmptyType] = (TypeAttributes.Public, "Test.Ns", "EmptyType", trObj);
        tdInfo[TD_AllTypesAttribute] = (TypeAttributes.Public | TypeAttributes.BeforeFieldInit, "Test.Ns", "AllTypesAttribute", trObj);
        tdInfo[TD_IsConst] = (TypeAttributes.Public, "System.Runtime.CompilerServices", "IsConst", trObj);
        tdInfo[TD_NotConst] = (TypeAttributes.Public, "Test.Ns", "NotConst", trObj);

        var fields = new List<FieldPlan>();
        FieldPlan F(int typeRid, string name, FieldAttributes attrs, Action<BlobBuilder> sig)
        {
            var p = new FieldPlan { TypeRid = typeRid, Name = name, Attributes = attrs, Signature = Blob(b, sig) };
            fields.Add(p);
            return p;
        }

        var methods = new List<MethodPlan>();
        MethodPlan M(int typeRid, string name, MethodAttributes attrs, MethodImplAttributes impl, Action<BlobBuilder> sig, params (ParameterAttributes Attr, string Name, int Seq)[] ps)
        {
            var p = new MethodPlan { TypeRid = typeRid, Name = name, Attributes = attrs, ImplAttributes = impl, Signature = Blob(b, sig) };
            foreach (var x in ps)
            {
                p.Params.Add(new ParamPlan { Attributes = x.Attr, Name = x.Name, Sequence = x.Seq });
            }
            methods.Add(p);
            return p;
        }

        // Enum Color fields.
        F(TD_Color, "value__", FieldAttributes.Public | FieldAttributes.SpecialName | FieldAttributes.RTSpecialName, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_Color, "Red", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_Color, "Green", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_Color, "Blue", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));

        F(TD_WideEnum, "value__", FieldAttributes.Public | FieldAttributes.SpecialName | FieldAttributes.RTSpecialName, bb => bb.WriteBytes(new byte[] { 0x06, 0x0B }));
        F(TD_WideEnum, "Big", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, bb => bb.WriteBytes(new byte[] { 0x06, 0x0B }));
        F(TD_WideEnum, "Small", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, bb => bb.WriteBytes(new byte[] { 0x06, 0x0B }));

        // MyClass fields: one per interesting signature construct.
        F(TD_MyClass, "f_prim", FieldAttributes.Private, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_MyClass, "f_string", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0E }));
        F(TD_MyClass, "f_obj", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x1C }));
        F(TD_MyClass, "f_val", FieldAttributes.Public, bb => { bb.WriteByte(0x06); bb.WriteByte(0x11); EncodeTD(bb, TD_ExplicitStruct); });
        F(TD_MyClass, "f_ext", FieldAttributes.Public, bb => { bb.WriteByte(0x06); bb.WriteByte(0x11); EncodeTR(bb, TR_Guid); });
        F(TD_MyClass, "f_ptr", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0F, 0x08 }));
        F(TD_MyClass, "f_szarray", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x1D, 0x08 }));
        F(TD_MyClass, "f_mdarray", FieldAttributes.Public, bb =>
        {
            bb.WriteBytes(new byte[] { 0x06, 0x14, 0x0E, 0x02 });
            bb.WriteCompressedInteger(2); bb.WriteCompressedInteger(3);
            bb.WriteCompressedInteger(2);
            bb.WriteCompressedSignedInteger(0); bb.WriteCompressedSignedInteger(1);
        });
        F(TD_MyClass, "f_mdarray_nosize", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x14, 0x08, 0x03, 0x00, 0x00 }));
        F(TD_MyClass, "f_pair", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x15); bb.WriteByte(0x12); EncodeTD(bb, TD_Pair);
            bb.WriteCompressedInteger(2); bb.WriteByte(0x08); bb.WriteByte(0x0E);
        });
        F(TD_MyClass, "f_pair_nested", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x15); bb.WriteByte(0x12); EncodeTD(bb, TD_Pair); bb.WriteCompressedInteger(2);
            bb.WriteByte(0x15); bb.WriteByte(0x12); EncodeTD(bb, TD_Pair); bb.WriteCompressedInteger(2); bb.WriteByte(0x08); bb.WriteByte(0x0E);
            bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_fnptr", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x1B, 0x01, 0x02, 0x02, 0x08, 0x0F, 0x0E }));
        F(TD_MyClass, "f_modreq", FieldAttributes.Public, bb => { bb.WriteByte(0x06); bb.WriteByte(0x1F); EncodeTD(bb, TD_ModReq); bb.WriteByte(0x08); });
        F(TD_MyClass, "f_modopt", FieldAttributes.Public, bb => { bb.WriteByte(0x06); bb.WriteByte(0x20); EncodeTD(bb, TD_ModOpt); bb.WriteByte(0x0E); });
        F(TD_MyClass, "f_modcombined", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x1F); EncodeTD(bb, TD_ModReq); bb.WriteByte(0x20); EncodeTD(bb, TD_ModOpt); bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_const_typedef", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x20); EncodeTD(bb, TD_IsConst); bb.WriteByte(0x0F); bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_const_typeref", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x20); EncodeTR(bb, TR_IsConst); bb.WriteByte(0x0F); bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_wrong_isconst", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x20); EncodeTR(bb, TR_WrongIsConst); bb.WriteByte(0x0F); bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_notconst", FieldAttributes.Public, bb =>
        {
            bb.WriteByte(0x06); bb.WriteByte(0x20); EncodeTD(bb, TD_NotConst); bb.WriteByte(0x0F); bb.WriteByte(0x08);
        });
        F(TD_MyClass, "f_typedref", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x16 }));
        F(TD_MyClass, "f_intptr", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x18 }));
        F(TD_MyClass, "f_uintptr", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x19 }));
        F(TD_MyClass, "f_sbyte", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x04 }));
        F(TD_MyClass, "f_byte", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x05 }));
        F(TD_MyClass, "f_bool", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x02 }));
        F(TD_MyClass, "f_char", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x03 }));
        F(TD_MyClass, "f_int16", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x06 }));
        F(TD_MyClass, "f_uint16", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x07 }));
        F(TD_MyClass, "f_uint32", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x09 }));
        F(TD_MyClass, "f_uint64", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0B }));
        F(TD_MyClass, "f_single", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0C }));
        F(TD_MyClass, "f_double", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0D }));
        F(TD_MyClass, "f_layout_extra", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_MyClass, "f_rva1", FieldAttributes.Public | FieldAttributes.Static, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_MyClass, "f_rva2", FieldAttributes.Public | FieldAttributes.Static, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_MyClass, "f_marshal1", FieldAttributes.Public | FieldAttributes.HasFieldMarshal, bb => bb.WriteBytes(new byte[] { 0x06, 0x0E }));
        F(TD_MyClass, "f_marshal2", FieldAttributes.Public | FieldAttributes.HasFieldMarshal, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));

        var constFields = new (string Name, FieldAttributes Attr, byte ElemType)[]
        {
            ("c_bool_true", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x02),
            ("c_bool_false", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x02),
            ("c_char", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x03),
            ("c_sbyte", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x04),
            ("c_byte", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x05),
            ("c_short", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x06),
            ("c_ushort", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x07),
            ("c_int", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x08),
            ("c_uint", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x09),
            ("c_long", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0A),
            ("c_ulong", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0B),
            ("c_float", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0C),
            ("c_double", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0D),
            ("c_string", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0E),
            ("c_string_empty", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x0E),
            ("c_nullref", FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault, 0x1C),
        };
        foreach (var cf in constFields)
        {
            byte elem = cf.ElemType;
            F(TD_MyClass, cf.Name, cf.Attr, bb => bb.WriteBytes(new byte[] { 0x06, elem }));
        }

        // Other type fields.
        F(TD_Pair, "f_gen0", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x13, 0x00 }));
        F(TD_Pair, "f_gen1", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x13, 0x01 }));
        F(TD_GenericStruct, "value", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x13, 0x00 }));
        F(TD_Outer, "f_outer", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_Deep, "f_deep", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_ExplicitStruct, "f_x", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_ExplicitStruct, "f_y", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_ExplicitStruct, "f_z", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 }));
        F(TD_SeqClass, "f_a", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x02 }));
        F(TD_SeqClass, "f_b", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x06 }));
        F(TD_SeqClass, "f_c", FieldAttributes.Public, bb => bb.WriteBytes(new byte[] { 0x06, 0x0D }));

        // Interfaces.
        M(TD_IMyInterface, "DoWork", MethodAttributes.Public | MethodAttributes.Abstract | MethodAttributes.Virtual | MethodAttributes.NewSlot | MethodAttributes.HideBySig,
            MethodImplAttributes.IL, bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x08 }),
            Ret(), (ParameterAttributes.In, "x", 1));
        M(TD_ISecond, "SecondOp", MethodAttributes.Public | MethodAttributes.Abstract | MethodAttributes.Virtual | MethodAttributes.NewSlot | MethodAttributes.HideBySig,
            MethodImplAttributes.IL, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01 }));

        // MyClass methods.
        M(TD_MyClass, "StaticMethod", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x04, 0x02, 0x08, 0x10, 0x08, 0x1D, 0x08, 0x10, 0x0E }),
            Ret(), (ParameterAttributes.In, "a", 1), (ParameterAttributes.Out, "b", 2), (ParameterAttributes.Optional | ParameterAttributes.HasDefault, "c", 3), (ParameterAttributes.Out, "d", 4));
        M(TD_MyClass, "GenericMethod", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.Virtual, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x30, 0x01, 0x02, 0x1E, 0x00, 0x1E, 0x00, 0x20, 0x14, 0x08 }),
            Ret(), (ParameterAttributes.None, "value", 1), (ParameterAttributes.None, "extra", 2));
        M(TD_MyClass, "VarArgMethod", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x05, 0x03, 0x08, 0x08, 0x08, 0x41, 0x0E }),
            Ret(), (ParameterAttributes.None, "a", 1), (ParameterAttributes.None, "b", 2), (ParameterAttributes.None, "c", 3));
        M(TD_MyClass, "ExplicitThisMethod", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.Virtual, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x60, 0x01, 0x01, 0x08 }),
            Ret(), (ParameterAttributes.None, "x", 1));
        M(TD_MyClass, "FnPtrParamMethod", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x01, 0x01, 0x1B, 0x02, 0x02, 0x08, 0x08, 0x0F, 0x0E }),
            Ret(), (ParameterAttributes.None, "callback", 1));
        M(TD_MyClass, "ModifiedReturnMethod", MethodAttributes.Public | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x02, 0x20, 0x14, 0x08, 0x1F, 0x10, 0x0E, 0x0F, 0x1F, 0x10, 0x08 }),
            Ret(), (ParameterAttributes.None, "text", 1), (ParameterAttributes.None, "ptr", 2));
        M(TD_MyClass, "NoParamRowsMethod", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x00, 0x01 }));
        M(TD_MyClass, "GenericTwo", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x10, 0x02, 0x01, 0x1E, 0x01, 0x1E, 0x00 }),
            Ret(), (ParameterAttributes.None, "first", 1));
        M(TD_MyClass, "get_PropInt", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x08 }));
        M(TD_MyClass, "set_PropInt", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x08 }), Ret(), (ParameterAttributes.None, "value", 1));
        M(TD_MyClass, "get_Item", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x02, 0x0E, 0x08, 0x08 }), Ret(), (ParameterAttributes.None, "i", 1), (ParameterAttributes.None, "j", 2));
        M(TD_MyClass, "set_Item", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x03, 0x01, 0x08, 0x08, 0x0E }), Ret(), (ParameterAttributes.None, "i", 1), (ParameterAttributes.None, "j", 2), (ParameterAttributes.None, "value", 3));
        M(TD_MyClass, "other_Item", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01 }));
        M(TD_MyClass, "set_PropStatic", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x01, 0x01, 0x02 }), Ret(), (ParameterAttributes.None, "value", 1));
        Action<BlobBuilder> eventAccessorSig = bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x12, 0x05 });
        foreach (string n in new[] { "add_MyEvent", "remove_MyEvent", "raise_MyEvent", "other_MyEvent", "add_MyEvent2", "remove_MyEvent2" })
        {
            M(TD_MyClass, n, MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName, MethodImplAttributes.IL,
                eventAccessorSig, Ret(), (ParameterAttributes.None, "value", 1));
        }
        M(TD_MyClass, "override_DoWork", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.Virtual | MethodAttributes.Final | MethodAttributes.NewSlot, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x08 }), Ret(), (ParameterAttributes.None, "x", 1));
        M(TD_MyClass, "override_SecondOp", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.Virtual | MethodAttributes.Final | MethodAttributes.NewSlot, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01 }));
        M(TD_MyClass, "ImportMethod1", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.PinvokeImpl | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x01, 0x01, 0x08 }), Ret(), (ParameterAttributes.None, "x", 1));
        M(TD_MyClass, "ImportMethod2", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.PinvokeImpl | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x01, 0x08, 0x0E }), Ret(), (ParameterAttributes.None, "name", 1));

        // Deep + attribute constructors.
        M(TD_Deep, "DeepMethod", MethodAttributes.Public | MethodAttributes.Static | MethodAttributes.HideBySig, MethodImplAttributes.IL,
            bb => bb.WriteBytes(new byte[] { 0x00, 0x00, 0x01 }));

        MethodPlan Ctor(int parameterCount, byte[] parameterSignatureBytes)
        {
            string[] names = new string[parameterCount];
            for (int i = 0; i < names.Length; i++)
            {
                names[i] = "p" + (i + 1).ToString(System.Globalization.CultureInfo.InvariantCulture);
            }
            var ps = new List<(ParameterAttributes, string, int)> { Ret() };
            for (int i = 0; i < parameterCount; i++)
            {
                ps.Add((ParameterAttributes.None, names[i], i + 1));
            }
            return M(TD_AllTypesAttribute, ".ctor", MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName | MethodAttributes.RTSpecialName,
                MethodImplAttributes.IL, bb =>
                {
                    bb.WriteByte(0x20); bb.WriteCompressedInteger(parameterCount); bb.WriteByte(0x01);
                    foreach (byte t in parameterSignatureBytes)
                    {
                        bb.WriteByte(t);
                    }
                }, ps.ToArray());
        }

        var ctorPlans = new List<MethodPlan>
        {
            Ctor(13, new byte[] { 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E }),
            Ctor(1, new byte[] { 0x0E }),
            Ctor(1, new byte[] { 0x11, 0x08 }),       // Color
            Ctor(1, new byte[] { 0x11, 0x0C }),       // WideEnum
            Ctor(1, new byte[] { 0x11, 0x19 }),       // Test.Beta.ExternalEnum typeref
            Ctor(1, new byte[] { 0x11, 0x15 }),       // BCL CallingConvention typeref
            Ctor(1, new byte[] { 0x12, 0x11 }),       // System.Type typeref
            Ctor(4, new byte[] { 0x1D, 0x08, 0x1D, 0x0E, 0x1D, 0x11, 0x08, 0x1D, 0x12, 0x11 }),
            Ctor(2, new byte[] { 0x1C, 0x1C }),
        };

        // Add TypeDefs with precomputed list starts.
        var fieldStarts = new int[tdInfo.Length];
        var methodStarts = new int[tdInfo.Length];
        int runningFields = 1;
        int runningMethods = 1;
        for (int rid = 1; rid < tdInfo.Length; rid++)
        {
            fieldStarts[rid] = runningFields;
            runningFields += fields.Count(f => f.TypeRid == rid);
            methodStarts[rid] = runningMethods;
            runningMethods += methods.Count(m => m.TypeRid == rid);
        }
        var tdHandles = new TypeDefinitionHandle[tdInfo.Length];
        for (int rid = 1; rid < tdInfo.Length; rid++)
        {
            var info = tdInfo[rid];
            tdHandles[rid] = b.AddTypeDefinition(info.Attr, b.GetOrAddString(info.Ns), b.GetOrAddString(info.Name), info.Base,
                MetadataTokens.FieldDefinitionHandle(fieldStarts[rid]), MetadataTokens.MethodDefinitionHandle(methodStarts[rid]));
        }

        // Add fields in rid order.
        var fieldHandles = new Dictionary<string, FieldDefinitionHandle>(StringComparer.Ordinal);
        foreach (FieldPlan fp in fields)
        {
            FieldDefinitionHandle fh = b.AddFieldDefinition(fp.Attributes, b.GetOrAddString(fp.Name), fp.Signature);
            fieldHandles[fp.Name] = fh;
        }

        // Add methods in rid order, then params.
        var methodHandles = new Dictionary<string, MethodDefinitionHandle>(StringComparer.Ordinal);
        var ctorHandles = new List<MethodDefinitionHandle>();
        int paramCursor = 1;
        var methodParamStarts = new List<int>();
        foreach (MethodPlan mp in methods)
        {
            methodParamStarts.Add(paramCursor);
            paramCursor += mp.Params.Count;
        }
        for (int i = 0; i < methods.Count; i++)
        {
            MethodPlan mp = methods[i];
            MethodDefinitionHandle mh = b.AddMethodDefinition(mp.Attributes, mp.ImplAttributes, b.GetOrAddString(mp.Name), mp.Signature, -1,
                MetadataTokens.ParameterHandle(methodParamStarts[i]));
            if (mp.Name == ".ctor")
            {
                ctorHandles.Add(mh);
            }
            else
            {
                methodHandles[mp.Name] = mh;
            }
        }
        var paramHandles = new Dictionary<(string Method, int Seq), ParameterHandle>();
        foreach (MethodPlan mp in methods)
        {
            foreach (ParamPlan pp in mp.Params)
            {
                ParameterHandle ph = b.AddParameter(pp.Attributes, b.GetOrAddString(pp.Name), pp.Sequence);
                if (mp.Name != ".ctor")
                {
                    paramHandles[(mp.Name, pp.Sequence)] = ph;
                }
            }
        }

        // Constants on enum literals and various field/param/property parents.
        b.AddConstant(fieldHandles["Red"], 0);
        b.AddConstant(fieldHandles["Green"], 1);
        b.AddConstant(fieldHandles["Blue"], 2);
        b.AddConstant(fieldHandles["Big"], ulong.MaxValue);
        b.AddConstant(fieldHandles["Small"], 0UL);
        b.AddConstant(fieldHandles["c_bool_true"], true);
        b.AddConstant(fieldHandles["c_bool_false"], false);
        b.AddConstant(fieldHandles["c_char"], 'Ω');
        b.AddConstant(fieldHandles["c_sbyte"], (sbyte)-128);
        b.AddConstant(fieldHandles["c_byte"], (byte)255);
        b.AddConstant(fieldHandles["c_short"], (short)-32768);
        b.AddConstant(fieldHandles["c_ushort"], (ushort)65535);
        b.AddConstant(fieldHandles["c_int"], int.MinValue);
        b.AddConstant(fieldHandles["c_uint"], uint.MaxValue);
        b.AddConstant(fieldHandles["c_long"], long.MinValue);
        b.AddConstant(fieldHandles["c_ulong"], ulong.MaxValue);
        b.AddConstant(fieldHandles["c_float"], 1.5f);
        b.AddConstant(fieldHandles["c_double"], -1.25d);
        b.AddConstant(fieldHandles["c_string"], "hello Ω \"quoted\" \\ \n\t end");
        b.AddConstant(fieldHandles["c_string_empty"], "");
        b.AddConstant(fieldHandles["c_nullref"], null);
        b.AddConstant(paramHandles[("StaticMethod", 4)], "fallback-value");
        b.AddConstant(paramHandles[("VarArgMethod", 1)], 7);

        // Interfaces.
        var ifaceImplMyClass1 = b.AddInterfaceImplementation(tdHandles[TD_MyClass], tdHandles[TD_IMyInterface]);
        var ifaceImplMyClass2 = b.AddInterfaceImplementation(tdHandles[TD_MyClass], tdHandles[TD_ISecond]);
        var ifaceImplOuter = b.AddInterfaceImplementation(tdHandles[TD_Outer], trObj);
        _ = ifaceImplMyClass2; _ = ifaceImplOuter;

        // Nested classes.
        b.AddNestedType(tdHandles[TD_Inner], tdHandles[TD_Outer]);
        b.AddNestedType(tdHandles[TD_Deep], tdHandles[TD_Inner]);

        // Layout tables must be appended in Parent order for MetadataReader lookups.
        b.AddTypeLayout(tdHandles[TD_ExplicitStruct], 1, 16);
        b.AddTypeLayout(tdHandles[TD_SeqClass], 8, 24);
        foreach (var (n, off) in new[]
        {
            ("f_prim", 0), ("f_string", 4), ("f_obj", 8), ("f_ext", 16), ("f_layout_extra", 24),
            ("f_x", 0), ("f_y", 4), ("f_z", 8),
        })
        {
            b.AddFieldLayout(fieldHandles[n], off);
        }

        // FieldRva rows (nonzero data RVAs; no mapped data is needed for metadata-only winmd).
        b.AddFieldRelativeVirtualAddress(fieldHandles["f_rva1"], 0x2050);
        b.AddFieldRelativeVirtualAddress(fieldHandles["f_rva2"], 0x2060);

        // FieldMarshal descriptors for fields and params.
        b.AddMarshallingDescriptor(paramHandles[("StaticMethod", 2)], Blob(b, bb => bb.WriteBytes(new byte[] { 0x1f, 0x01 })));
        b.AddMarshallingDescriptor(paramHandles[("FnPtrParamMethod", 1)], Blob(b, bb => bb.WriteBytes(new byte[] { 0x03, 0x00 })));
        b.AddMarshallingDescriptor(fieldHandles["f_marshal1"], Blob(b, bb => bb.WriteBytes(new byte[] { 0x03 })));
        b.AddMarshallingDescriptor(fieldHandles["f_marshal2"], Blob(b, bb => bb.WriteBytes(new byte[] { 0x04, 0x00 })));

        // DeclSecurity rows.
        b.AddDeclarativeSecurityAttribute((EntityHandle)asm, DeclarativeSecurityAction.Demand, Blob(b, bb => bb.WriteBytes(new byte[] { 0x2e, 0x01, 0x80, 0x00, 0x00 })));
        b.AddDeclarativeSecurityAttribute(tdHandles[TD_MyClass], DeclarativeSecurityAction.Assert, Blob(b, bb => bb.WriteBytes(new byte[] { 0x2e, 0x02 })));
        b.AddDeclarativeSecurityAttribute(methodHandles["StaticMethod"], DeclarativeSecurityAction.LinkDemand, Blob(b, bb => bb.WriteBytes(new byte[] { 0x2e, 0x03, 0x04 })));

        // MethodSemantics, maps, properties, events.
        var propInt = b.AddProperty(PropertyAttributes.None, b.GetOrAddString("PropInt"), Blob(b, bb => bb.WriteBytes(new byte[] { 0x28, 0x00, 0x08 })));
        var propItem = b.AddProperty(PropertyAttributes.None, b.GetOrAddString("Item"), Blob(b, bb => bb.WriteBytes(new byte[] { 0x28, 0x02, 0x0e, 0x08, 0x08 })));
        var propStatic = b.AddProperty(PropertyAttributes.None, b.GetOrAddString("PropStatic"), Blob(b, bb => bb.WriteBytes(new byte[] { 0x08, 0x00, 0x02 })));
        b.AddPropertyMap(tdHandles[TD_MyClass], propInt);
        var evChanged = b.AddEvent(EventAttributes.None, b.GetOrAddString("Changed"), trObj);
        var evChanged2 = b.AddEvent(EventAttributes.None, b.GetOrAddString("Changed2"), trObj);
        b.AddEventMap(tdHandles[TD_MyClass], evChanged);

        b.AddMethodSemantics(evChanged, (MethodSemanticsAttributes)0x0008, methodHandles["add_MyEvent"]);
        b.AddMethodSemantics(evChanged, (MethodSemanticsAttributes)0x0010, methodHandles["remove_MyEvent"]);
        b.AddMethodSemantics(evChanged, (MethodSemanticsAttributes)0x0020, methodHandles["raise_MyEvent"]);
        b.AddMethodSemantics(evChanged, MethodSemanticsAttributes.Other, methodHandles["other_MyEvent"]);
        b.AddMethodSemantics(propInt, MethodSemanticsAttributes.Getter, methodHandles["get_PropInt"]);
        b.AddMethodSemantics(propInt, MethodSemanticsAttributes.Setter, methodHandles["set_PropInt"]);
        b.AddMethodSemantics(evChanged2, (MethodSemanticsAttributes)0x0008, methodHandles["add_MyEvent2"]);
        b.AddMethodSemantics(evChanged2, (MethodSemanticsAttributes)0x0010, methodHandles["remove_MyEvent2"]);
        b.AddMethodSemantics(propItem, MethodSemanticsAttributes.Getter, methodHandles["get_Item"]);
        b.AddMethodSemantics(propItem, MethodSemanticsAttributes.Setter, methodHandles["set_Item"]);
        b.AddMethodSemantics(propItem, MethodSemanticsAttributes.Other, methodHandles["other_Item"]);
        b.AddMethodSemantics(propStatic, MethodSemanticsAttributes.Setter, methodHandles["set_PropStatic"]);
        b.AddConstant(propInt, 7);

        // MethodImpl rows.
        b.AddMethodImplementation(tdHandles[TD_MyClass], methodHandles["override_DoWork"], methodHandles["DoWork"]);
        b.AddMethodImplementation(tdHandles[TD_MyClass], methodHandles["override_SecondOp"], methodHandles["SecondOp"]);

        // ImplMap rows.
        b.AddMethodImport(methodHandles["ImportMethod1"],
            MethodImportAttributes.CallingConventionCDecl | MethodImportAttributes.CharSetAnsi | MethodImportAttributes.ExactSpelling,
            b.GetOrAddString("Kernel32Func"), mrKernel);
        b.AddMethodImport(methodHandles["ImportMethod2"],
            MethodImportAttributes.CallingConventionStdCall | MethodImportAttributes.CharSetUnicode,
            b.GetOrAddString("OtherFunc"), mrOther);

        // Generic parameters and constraints.
        var gpTKey = b.AddGenericParameter(tdHandles[TD_Pair], GenericParameterAttributes.Covariant, b.GetOrAddString("TKey"), 0);
        var gpTValue = b.AddGenericParameter(tdHandles[TD_Pair], GenericParameterAttributes.ReferenceTypeConstraint | GenericParameterAttributes.DefaultConstructorConstraint, b.GetOrAddString("TValue"), 1);
        var gpStructT = b.AddGenericParameter(tdHandles[TD_GenericStruct], GenericParameterAttributes.None, b.GetOrAddString("T"), 0);
        var gpMethodT = b.AddGenericParameter(methodHandles["GenericMethod"], GenericParameterAttributes.None, b.GetOrAddString("TMethod"), 0);
        var gpTwoT = b.AddGenericParameter(methodHandles["GenericTwo"], GenericParameterAttributes.None, b.GetOrAddString("T"), 0);
        var gpTwoU = b.AddGenericParameter(methodHandles["GenericTwo"], GenericParameterAttributes.None, b.GetOrAddString("U"), 1);
        _ = gpStructT;
        b.AddGenericParameterConstraint(gpTKey, (EntityHandle)tdHandles[TD_IMyInterface]);
        b.AddGenericParameterConstraint(gpTValue, trObj);
        b.AddGenericParameterConstraint(gpMethodT, (EntityHandle)tdHandles[TD_IMyInterface]);
        b.AddGenericParameterConstraint(gpTwoU, trGuid);

        // MethodSpecs.
        b.AddMethodSpecification(methodHandles["GenericMethod"], Blob(b, bb => bb.WriteBytes(new byte[] { 0x0a, 0x01, 0x08 })));
        b.AddMethodSpecification(methodHandles["GenericTwo"], Blob(b, bb =>
        {
            bb.WriteBytes(new byte[] { 0x0a, 0x02, 0x0e, 0x15, 0x12 }); EncodeTD(bb, TD_Pair);
            bb.WriteCompressedInteger(2); bb.WriteByte(0x08); bb.WriteByte(0x0e);
        }));

        // StandAloneSigs: two method call-site signatures and two local signatures.
        b.AddStandaloneSignature(Blob(b, bb => bb.WriteBytes(new byte[] { 0x00, 0x02, 0x08, 0x08, 0x08 })));
        var saVarArgs = b.AddStandaloneSignature(Blob(b, bb => bb.WriteBytes(new byte[] { 0x05, 0x00, 0x02, 0x08, 0x08, 0x41, 0x0e })));
        var saLocalsSimple = b.AddStandaloneSignature(Blob(b, bb => bb.WriteBytes(new byte[] { 0x07, 0x04, 0x08, 0x0e, 0x10, 0x08, 0x1d, 0x03 })));
        var saLocalsComplex = b.AddStandaloneSignature(Blob(b, bb =>
        {
            bb.WriteByte(0x07);
            bb.WriteCompressedInteger(10);
            bb.WriteBytes(new byte[] { 0x45, 0x1d, 0x0e });                 // pinned string[]
            bb.WriteBytes(new byte[] { 0x10, 0x08 });                       // byref int32
            bb.WriteBytes(new byte[] { 0x0f, 0x10, 0x08 });                 // ptr byref int32
            bb.WriteBytes(new byte[] { 0x14, 0x08, 0x02 });                 // int32[0...,0...] with sizes/lb
            bb.WriteCompressedInteger(2); bb.WriteCompressedInteger(2); bb.WriteCompressedInteger(3);
            bb.WriteCompressedInteger(2);
            bb.WriteCompressedSignedInteger(0); bb.WriteCompressedSignedInteger(1);
            bb.WriteBytes(new byte[] { 0x1b, 0x01, 0x02, 0x02, 0x08, 0x0f, 0x0e }); // fnptr C bool(int32, string*)
            bb.WriteBytes(new byte[] { 0x1f, 0x10, 0x08 });                 // modreq ModReq int32
            bb.WriteBytes(new byte[] { 0x20, 0x14, 0x1d, 0x08 });           // modopt ModOpt int32[]
            bb.WriteBytes(new byte[] { 0x15, 0x12 }); EncodeTD(bb, TD_Pair); bb.WriteCompressedInteger(2); bb.WriteByte(0x08); bb.WriteByte(0x0e); // Pair<int32,string>
            bb.WriteBytes(new byte[] { 0x13, 0x00 });                       // !0
            bb.WriteBytes(new byte[] { 0x1e, 0x00 });                       // !!0
        }));

        // MemberRefs.
        var mrField1 = b.AddMemberReference(tdHandles[TD_MyClass], b.GetOrAddString("f_prim"), Blob(b, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 })));
        var mrFieldSpec = b.AddMemberReference(ts1, b.GetOrAddString("Length"), Blob(b, bb => bb.WriteBytes(new byte[] { 0x06, 0x08 })));
        Action<BlobBuilder> instVoid = bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01 });
        var mrCtorBase = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"), Blob(b, instVoid));
        var mrGenericRef = b.AddMemberReference(trObj, b.GetOrAddString("GenericRef"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x30, 0x02, 0x01, 0x1e, 0x01, 0x1e, 0x00 })));
        var mrVarArgRef = b.AddMemberReference(trObj, b.GetOrAddString("VarArgRef"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x25, 0x00, 0x02, 0x08, 0x08, 0x41, 0x0e })));
        var mrGlobalFunc = b.AddMemberReference(mrKernel, b.GetOrAddString("GlobalFunc"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x00, 0x01, 0x09, 0x09 })));
        var mrSpecMethod = b.AddMemberReference(ts1, b.GetOrAddString("SpecMethod"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01 })));
        var mrCtorString = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01, 0x01, 0x0e })));
        var mrCtorEnumExternal = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x11, 0x19 })));
        var mrCtorType = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x12, 0x11 })));
        var mrCtorObject = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01, 0x01, 0x1c })));
        var mrCtorArray = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01, 0x01, 0x1d, 0x08 })));
        var mrCtorEnumCache = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x11, 0x08 })));
        var mrCtorEnumWide = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x01, 0x01, 0x11, 0x0c })));
        var mrCtorCallConvBcl = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x01, 0x01, 0x11, 0x15 })));
        var mrCtorArrays = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x04, 0x01, 0x1d, 0x08, 0x1d, 0x0e, 0x1d, 0x11, 0x08, 0x1d, 0x12, 0x11 })));
        var mrCtorObjects = b.AddMemberReference(trObj, b.GetOrAddString(".ctor"),
            Blob(b, bb => bb.WriteBytes(new byte[] { 0x20, 0x00, 0x02, 0x01, 0x1c, 0x1c })));
        _ = mrCtorBase; _ = mrField1; _ = mrFieldSpec; _ = mrSpecMethod;

        // Custom attributes: build blobs with BlobEncoder.
        BlobHandle CaBlob(Action<FixedArgumentsEncoder> fixedArgs, Action<CustomAttributeNamedArgumentsEncoder>? namedArgs = null)
        {
            var bb = new BlobBuilder();
            new BlobEncoder(bb).CustomAttributeSignature(fixedArgs, namedArgs ?? (n => n.Count(0)));
            return b.GetOrAddBlob(bb);
        }

        // 1) Every primitive as a fixed argument.
        BlobHandle caPrims = CaBlob(f =>
        {
            f.AddArgument().Scalar().Constant(true);
            f.AddArgument().Scalar().Constant('Ω');
            f.AddArgument().Scalar().Constant((sbyte)-42);
            f.AddArgument().Scalar().Constant((byte)200);
            f.AddArgument().Scalar().Constant((short)-1234);
            f.AddArgument().Scalar().Constant((ushort)65000);
            f.AddArgument().Scalar().Constant(-123456789);
            f.AddArgument().Scalar().Constant(4000000000u);
            f.AddArgument().Scalar().Constant(-1234567890123456789L);
            f.AddArgument().Scalar().Constant(18446744073709551615UL);
            f.AddArgument().Scalar().Constant(1.5f);
            f.AddArgument().Scalar().Constant(-2.25d);
            f.AddArgument().Scalar().Constant("héllo\n\"CA\"\\");
        });
        b.AddCustomAttribute((EntityHandle)tdHandles[TD_MyClass], (EntityHandle)ctorHandles[0], caPrims);

        // 2) Named arguments of every supported shape.
        BlobHandle caNamed = CaBlob(
            f => f.AddArgument().Scalar().Constant("root"),
            n =>
            {
                NamedArgumentsEncoder args = n.Count(11);
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().Boolean(); nm.Name("Flag"); l.Scalar().Constant(true);
                }
                {
                    args.AddArgument(false, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().Int32(); nm.Name("Number"); l.Scalar().Constant(-77);
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().String(); nm.Name("Text"); l.Scalar().Constant("named\"text\n");
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().String(); nm.Name("NullText"); l.Scalar().Constant(null!);
                }
                {
                    args.AddArgument(false, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().Enum("Test.Ns.Color, Test.Alpha"); nm.Name("Mode"); l.Scalar().Constant(2);
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.ScalarType().SystemType(); nm.Name("Kind"); l.Scalar().SystemType("System.Guid");
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.Object(); nm.Name("Boxed"); l.TaggedScalar(et => et.Int32(), se => se.Constant(4242));
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.SZArray().ElementType().Int32(); nm.Name("Numbers");
                    var v = l.Vector().Count(3);
                    v.AddLiteral().Scalar().Constant(1); v.AddLiteral().Scalar().Constant(2); v.AddLiteral().Scalar().Constant(3);
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.SZArray().ElementType().String(); nm.Name("Strings");
                    var v = l.Vector().Count(2);
                    v.AddLiteral().Scalar().Constant("a"); v.AddLiteral().Scalar().Constant("b");
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.SZArray().ElementType().SystemType(); nm.Name("Types");
                    var v = l.Vector().Count(2);
                    v.AddLiteral().Scalar().SystemType("System.Int32"); v.AddLiteral().Scalar().SystemType("System.String");
                }
                {
                    args.AddArgument(true, out NamedArgumentTypeEncoder t, out NameEncoder nm, out LiteralEncoder l);
                    t.SZArray().ElementType().Enum("Test.Ns.Color, Test.Alpha"); nm.Name("Modes");
                    var v = l.Vector().Count(2);
                    v.AddLiteral().Scalar().Constant(1); v.AddLiteral().Scalar().Constant(2);
                }
            });
        b.AddCustomAttribute((EntityHandle)tdHandles[TD_MyClass], (EntityHandle)ctorHandles[1], caNamed);

        // 3) Enum-typed fixed arguments: same assembly, wide underlying, cross-winmd, BCL.
        b.AddCustomAttribute((EntityHandle)fieldHandles["f_prim"], (EntityHandle)ctorHandles[2],
            CaBlob(f => f.AddArgument().Scalar().Constant(1)));
        b.AddCustomAttribute((EntityHandle)evChanged, (EntityHandle)ctorHandles[3],
            CaBlob(f => f.AddArgument().Scalar().Constant(ulong.MaxValue)));
        b.AddCustomAttribute((EntityHandle)asm, (EntityHandle)ctorHandles[4],
            CaBlob(f => f.AddArgument().Scalar().Constant(2)));
        b.AddCustomAttribute((EntityHandle)arBeta, (EntityHandle)ctorHandles[5],
            CaBlob(f => f.AddArgument().Scalar().Constant(3)));

        // 4) System.Type fixed argument.
        b.AddCustomAttribute((EntityHandle)mrKernel, (EntityHandle)ctorHandles[6],
            CaBlob(f => f.AddArgument().Scalar().SystemType("System.Collections.Generic.List`1[[System.Int32, System.Private.CoreLib]], System.Private.CoreLib")));

        // 5) SZARRAY fixed arguments.
        BlobHandle caArrays = CaBlob(f =>
        {
            var v1 = f.AddArgument().Vector().Count(3);
            v1.AddLiteral().Scalar().Constant(1); v1.AddLiteral().Scalar().Constant(2); v1.AddLiteral().Scalar().Constant(3);
            var v2 = f.AddArgument().Vector().Count(2);
            v2.AddLiteral().Scalar().Constant("a"); v2.AddLiteral().Scalar().Constant("b");
            var v3 = f.AddArgument().Vector().Count(3);
            v3.AddLiteral().Scalar().Constant(0); v3.AddLiteral().Scalar().Constant(1); v3.AddLiteral().Scalar().Constant(2);
            var v4 = f.AddArgument().Vector().Count(2);
            v4.AddLiteral().Scalar().SystemType("System.Int32"); v4.AddLiteral().Scalar().SystemType("System.String");
        });
        b.AddCustomAttribute((EntityHandle)methodHandles["StaticMethod"], (EntityHandle)ctorHandles[7], caArrays);

        // 6) Tagged (boxed) object fixed arguments.
        BlobHandle caObjects = CaBlob(f =>
        {
            f.AddArgument().TaggedScalar(et => et.Int32(), se => se.Constant(42));
            f.AddArgument().TaggedScalar(et => et.String(), se => se.Constant("boxed"));
        });
        b.AddCustomAttribute((EntityHandle)paramHandles[("StaticMethod", 1)], (EntityHandle)ctorHandles[8], caObjects);

        // 7) Null string fixed argument.
        b.AddCustomAttribute((EntityHandle)fieldHandles["f_obj"], (EntityHandle)ctorHandles[1],
            CaBlob(f => f.AddArgument().Scalar().Constant(null!)));

        // 8) Attributes on many HasCustomAttribute parent kinds.
        void SimpleCa(EntityHandle parent, string text)
        {
            b.AddCustomAttribute(parent, (EntityHandle)ctorHandles[1],
                CaBlob(f => f.AddArgument().Scalar().Constant(text)));
        }

        SimpleCa(tdHandles[TD_Outer], "typedef-outer");
        SimpleCa(tdHandles[TD_Deep], "typedef-deep");
        SimpleCa(methodHandles["VarArgMethod"], "method");
        SimpleCa(paramHandles[("StaticMethod", 2)], "param");
        SimpleCa(ifaceImplMyClass1, "interfaceimpl");
        SimpleCa(mrField1, "memberref-field");
        SimpleCa(mrCtorString, "memberref-method");
        SimpleCa(propInt, "property");
        SimpleCa(evChanged, "event");
        SimpleCa(arUnsigned, "assemblyref");
        SimpleCa(mrOther, "moduleref");
        SimpleCa(ts1, "typespec");
        SimpleCa(gpTKey, "genericparam");
        SimpleCa(saVarArgs, "standalonesig");
        SimpleCa(resEmbedded, "manifestresource");
        SimpleCa(etForwarder, "exportedtype");
        SimpleCa(afExtra, "assemblyfile");

        _ = gpTwoT;
        _ = gpTwoU;
        _ = trCallingConvention;
        _ = trType;
        _ = trExternalEnum;
        _ = trOuter;
        _ = trInner;
        _ = trDeep;
        _ = mrGenericRef;
        _ = mrVarArgRef;
        _ = mrGlobalFunc;
        _ = mrSpecMethod;
        _ = mrCtorBase;
        _ = mrCtorEnumExternal;
        _ = mrCtorType;
        _ = mrCtorObject;
        _ = mrCtorArray;
        _ = mrCtorEnumCache;
        _ = mrCtorEnumWide;
        _ = mrCtorCallConvBcl;
        _ = mrCtorArrays;
        _ = mrCtorObjects;
        _ = saLocalsComplex;
        _ = gpStructT;

        // Table-order validation is suppressed because Constant/CustomAttribute rows are
        // intentionally appended in a different order; all APIs the exporter relies on (layouts,
        // field RVAs, marshal descriptors, maps, semantics) are still appended in sorted order.
        WritePe(b, path, suppressValidation: true);
    }

    // ------------------------------------------------------------------ Test.Beta.winmd

    public static void BuildBeta(string path, string assemblyName = "Test.Beta", Version? version = null)
    {
        var b = new MetadataBuilder();
        var mod = b.AddModule(0, b.GetOrAddString(BetaFile), b.GetOrAddGuid(BetaMvid), default, default);
        var asm = b.AddAssembly(b.GetOrAddString(assemblyName), version ?? new Version(2, 0, 0, 0), b.GetOrAddString(""),
            b.GetOrAddBlob(BetaPublicKey), AssemblyFlags.PublicKey, AssemblyHashAlgorithm.Sha1);
        var ar = b.AddAssemblyReference(b.GetOrAddString("netstandard"), new Version(2, 1, 0, 0),
            b.GetOrAddString(""), default, (AssemblyFlags)0, default);
        var trEnum = b.AddTypeReference(ar, b.GetOrAddString("System"), b.GetOrAddString("Enum"));
        var tdModule = b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdEnum = b.AddTypeDefinition(TypeAttributes.Public | TypeAttributes.Sealed, b.GetOrAddString("Test.Beta"),
            b.GetOrAddString("ExternalEnum"), trEnum, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var fValue = b.AddFieldDefinition(FieldAttributes.Public | FieldAttributes.SpecialName | FieldAttributes.RTSpecialName,
            b.GetOrAddString("value__"), b.GetOrAddBlob(new byte[] { 0x06, 0x08 }));
        var fOne = b.AddFieldDefinition(FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault,
            b.GetOrAddString("One"), b.GetOrAddBlob(new byte[] { 0x06, 0x08 }));
        var fTwo = b.AddFieldDefinition(FieldAttributes.Public | FieldAttributes.Static | FieldAttributes.Literal | FieldAttributes.HasDefault,
            b.GetOrAddString("Two"), b.GetOrAddBlob(new byte[] { 0x06, 0x08 }));
        b.AddConstant(fOne, 1);
        b.AddConstant(fTwo, 2);
        _ = mod; _ = asm; _ = tdModule; _ = tdEnum; _ = fValue;
        WritePe(b, path);
    }

    // ------------------------------------------------------------------ module-only (no Assembly row)

    public static void BuildModuleOnly(string path)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString(ModuleOnlyFile), b.GetOrAddGuid(ModuleOnlyMvid), default, default);
        b.AddTypeReference(default, b.GetOrAddString("Test.Only"), b.GetOrAddString("Dangling"));
        var tdModule = b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdType = b.AddTypeDefinition(TypeAttributes.Public | TypeAttributes.BeforeFieldInit, b.GetOrAddString("Test.Only"),
            b.GetOrAddString("T"), default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        b.AddFieldDefinition(FieldAttributes.Public, b.GetOrAddString("value"), b.GetOrAddBlob(new byte[] { 0x06, 0x08 }));
        _ = tdModule; _ = tdType;
        WritePe(b, path, suppressValidation: true);
    }

    // ------------------------------------------------------------------ WinRT-like assembly (projection must stay disabled)

    public static void BuildWinRtLike(string path)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString(WinRtFile), b.GetOrAddGuid(WinRtMvid), default, default);
        b.AddAssembly(b.GetOrAddString("Test.WinRt"), new Version(1, 0, 0, 0), b.GetOrAddString(""),
            default, AssemblyFlags.WindowsRuntime, AssemblyHashAlgorithm.Sha1);
        var ar = b.AddAssemblyReference(b.GetOrAddString("Windows.Foundation"), new Version(1, 0, 0, 0),
            b.GetOrAddString(""), default, AssemblyFlags.WindowsRuntime, default);
        var trWinUri = b.AddTypeReference(ar, b.GetOrAddString("Windows.Foundation"), b.GetOrAddString("Uri"));
        var trSysUri = b.AddTypeReference(ar, b.GetOrAddString("System"), b.GetOrAddString("Uri"));
        var tdModule = b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdHolder = b.AddTypeDefinition(TypeAttributes.Public, b.GetOrAddString("Test.WinRt"), b.GetOrAddString("Holder"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        b.AddFieldDefinition(FieldAttributes.Public, b.GetOrAddString("uriField"),
            b.GetOrAddBlob(new byte[] { 0x06, 0x12, 0x05 }));
        _ = trWinUri; _ = trSysUri; _ = tdModule; _ = tdHolder;
        WritePe(b, path, suppressValidation: true);
    }

    // ------------------------------------------------------------------ failure fixtures

    public static void BuildExternalEnumConsumer(string path, string assemblyName = "Test.MissingEnum")
    {
        BuildExternalEnumMetadata(path, assemblyName, namedEnum: false, serializedName: null);
    }

    public static void BuildSerializedEnumConsumer(string path, string serializedName)
    {
        BuildExternalEnumMetadata(path, "Test.UnknownSerialized", namedEnum: true, serializedName);
    }

    private static void BuildExternalEnumMetadata(string path, string assemblyName, bool namedEnum, string? serializedName)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString(Path.GetFileName(path)), b.GetOrAddGuid(Guid.NewGuid()), default, default);
        var assembly = b.AddAssembly(b.GetOrAddString(assemblyName), new Version(1, 0, 0, 0), b.GetOrAddString(""),
            default, (AssemblyFlags)0, AssemblyHashAlgorithm.Sha1);
        var arBeta = b.AddAssemblyReference(b.GetOrAddString("Test.Beta"), new Version(2, 0, 0, 0),
            b.GetOrAddString(""), b.GetOrAddBlob(BetaPublicKey), AssemblyFlags.PublicKey, default);
        var trExternal = b.AddTypeReference(arBeta, b.GetOrAddString("Test.Beta"), b.GetOrAddString("ExternalEnum"));
        if (namedEnum)
        {
            // A second input with the same unqualified enum name makes an unqualified
            // serialized identity ambiguous. The assembly-qualified case must still win.
            b.AddTypeDefinition(TypeAttributes.Public | TypeAttributes.Sealed, b.GetOrAddString("Test.Beta"),
                b.GetOrAddString("Enum"), default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
            b.AddFieldDefinition(FieldAttributes.Public | FieldAttributes.SpecialName | FieldAttributes.RTSpecialName,
                b.GetOrAddString("value__"), b.GetOrAddBlob(new byte[] { 0x06, 0x08 }));
        }
        b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdAttribute = b.AddTypeDefinition(TypeAttributes.Public, b.GetOrAddString("Test"), b.GetOrAddString("ExternalAttribute"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var ctorSignature = new BlobBuilder();
        ctorSignature.WriteByte(0x20);
        ctorSignature.WriteCompressedInteger(namedEnum ? 0 : 1);
        ctorSignature.WriteByte(0x01);
        if (!namedEnum)
        {
            ctorSignature.WriteByte(0x11);
            ctorSignature.WriteCompressedInteger((MetadataTokens.GetRowNumber(trExternal) << 2) | 1);
        }
        var ctor = b.AddMethodDefinition(MethodAttributes.Public | MethodAttributes.SpecialName | MethodAttributes.RTSpecialName,
            MethodImplAttributes.IL, b.GetOrAddString(".ctor"), b.GetOrAddBlob(ctorSignature), -1, MetadataTokens.ParameterHandle(1));
        b.AddParameter(ParameterAttributes.None, b.GetOrAddString(""), 0);
        if (!namedEnum)
        {
            b.AddParameter(ParameterAttributes.None, b.GetOrAddString("mode"), 1);
        }
        var blob = new BlobBuilder();
        var encoder = new BlobEncoder(blob);
        if (namedEnum)
        {
            encoder.CustomAttributeSignature(f => { }, n =>
            {
                n.Count(1).AddArgument(false, out NamedArgumentTypeEncoder t, out NameEncoder name, out LiteralEncoder value);
                t.ScalarType().Enum(serializedName!); name.Name("Mode"); value.Scalar().Constant(1);
            });
        }
        else
        {
            encoder.CustomAttributeSignature(f => f.AddArgument().Scalar().Constant(1), n => n.Count(0));
        }
        b.AddCustomAttribute((EntityHandle)assembly, (EntityHandle)ctor, b.GetOrAddBlob(blob));
        _ = tdAttribute;
        WritePe(b, path, suppressValidation: true);
    }

    public static void BuildBadCa(string path)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString("Test.BadCa.winmd"), b.GetOrAddGuid(new Guid("77777777-7777-7777-7777-777777777777")), default, default);
        b.AddAssembly(b.GetOrAddString("Test.BadCa"), new Version(1, 0, 0, 0), b.GetOrAddString(""), default, (AssemblyFlags)0, AssemblyHashAlgorithm.Sha1);
        var tdModule = b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdC = b.AddTypeDefinition(TypeAttributes.Public, b.GetOrAddString("Test.Bad"), b.GetOrAddString("C"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var mCtor = b.AddMethodDefinition(MethodAttributes.Public | MethodAttributes.HideBySig | MethodAttributes.SpecialName | MethodAttributes.RTSpecialName,
            MethodImplAttributes.IL, b.GetOrAddString(".ctor"), b.GetOrAddBlob(new byte[] { 0x20, 0x00, 0x01, 0x01, 0x0e }), -1,
            MetadataTokens.ParameterHandle(1));
        b.AddParameter(ParameterAttributes.None, b.GetOrAddString(""), 0);
        b.AddParameter(ParameterAttributes.None, b.GetOrAddString("s"), 1);
        // Bad prolog / truncated attribute blob: DecodeValue must fail with constructor + blob offset context.
        b.AddCustomAttribute((EntityHandle)tdC, (EntityHandle)mCtor, b.GetOrAddBlob(new byte[] { 0x00, 0x00, 0x00, 0x00, 0x00 }));
        _ = tdModule;
        WritePe(b, path, suppressValidation: true);
    }

    public static void BuildBadTypeSpec(string path)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString("Test.BadSpec.winmd"), b.GetOrAddGuid(new Guid("88888888-8888-8888-8888-888888888888")), default, default);
        b.AddAssembly(b.GetOrAddString("Test.BadSpec"), new Version(1, 0, 0, 0), b.GetOrAddString(""), default, (AssemblyFlags)0, AssemblyHashAlgorithm.Sha1);
        b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        b.AddTypeDefinition(TypeAttributes.Public, b.GetOrAddString("Test.Bad"), b.GetOrAddString("S"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        // 0x21 is not a valid element type in a TypeSpec signature.
        b.AddTypeSpecification(b.GetOrAddBlob(new byte[] { 0x21 }));
        WritePe(b, path, suppressValidation: true);
    }

    public static void BuildEncLog(string path)
    {
        var b = new MetadataBuilder();
        b.AddModule(0, b.GetOrAddString("Test.Enc.winmd"), b.GetOrAddGuid(new Guid("99999999-9999-9999-9999-999999999999")), default, default);
        b.AddAssembly(b.GetOrAddString("Test.Enc"), new Version(1, 0, 0, 0), b.GetOrAddString(""), default, (AssemblyFlags)0, AssemblyHashAlgorithm.Sha1);
        var tdModule = b.AddTypeDefinition(TypeAttributes.NotPublic, b.GetOrAddString(""), b.GetOrAddString("<Module>"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        var tdT = b.AddTypeDefinition(TypeAttributes.Public, b.GetOrAddString("Test.Enc"), b.GetOrAddString("T"),
            default, MetadataTokens.FieldDefinitionHandle(1), MetadataTokens.MethodDefinitionHandle(1));
        b.AddEncLogEntry((EntityHandle)tdT, EditAndContinueOperation.Default);
        b.AddEncMapEntry((EntityHandle)tdT);
        _ = tdModule;
        WritePe(b, path, suppressValidation: true);
    }
}
