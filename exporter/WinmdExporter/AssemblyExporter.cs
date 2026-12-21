// SPDX-License-Identifier: ISC
using System.Collections.Immutable;
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Security.Cryptography;
using System.Text.Json;

namespace WinmdExporter;

/// <summary>Exports every exposed ECMA metadata table of one winmd in strict table-id then RID order.</summary>
internal sealed class AssemblyExporter
{
    private readonly OpenedAssembly _asm;
    private readonly MetadataReader _r;
    private readonly IReadOnlyList<OpenedAssembly> _all;
    private readonly EnumUnderlyingResolver _enums;
    private readonly RecordWriter _writer;
    private readonly TypeSignatureProvider _types = new();
    private readonly AttributeTypeProvider _attrTypes;
    private readonly CustomAttributeValueWriter _caWriter;
    private readonly int[] _emitted = new int[Exporter.LastCliTableIndex + 1];

    public AssemblyExporter(OpenedAssembly asm, IReadOnlyList<OpenedAssembly> all, EnumUnderlyingResolver enums, RecordWriter writer)
    {
        _asm = asm;
        _r = asm.Reader;
        _all = all;
        _enums = enums;
        _writer = writer;
        _attrTypes = new AttributeTypeProvider(asm, enums);
        _caWriter = new CustomAttributeValueWriter(_attrTypes);
    }

    private int Row(TableIndex table) => _r.GetTableRowCount(table);

    public AssemblyReport Run()
    {
        try
        {
            return RunCore();
        }
        catch (ExporterException ex) when (!ex.Message.StartsWith("[assembly=", StringComparison.Ordinal))
        {
            throw new ExporterException($"[assembly={_asm.Index} {_asm.IdentityKey} file={_asm.Input.RelativePath}] {ex.Message}", ex);
        }
    }

    private AssemblyReport RunCore()
    {
        // Validate no debug tables are silently mistaken for CLI tables; debug tables are explicitly
        // out of scope for this IR (they normally do not exist in winmd files).
        for (int t = 0; t <= Exporter.LastCliTableIndex; t++)
        {
            _ = Row((TableIndex)t); // any corruption surfaces here before records are written
        }

        ExportModule();
        ExportTypeRefs();
        ExportTypeDefs();
        ExportFields();
        ExportMethodDefs();
        ExportParams();
        ExportInterfaceImpls();
        ExportMemberRefs();
        ExportConstants();
        ExportCustomAttributes();
        ExportFieldMarshals();
        ExportDeclSecurity();
        ExportClassLayouts();
        ExportFieldLayouts();
        ExportStandAloneSigs();
        ExportEventMaps();
        ExportEvents();
        ExportPropertyMaps();
        ExportProperties();
        ExportMethodSemantics();
        ExportMethodImpls();
        ExportModuleRefs();
        ExportTypeSpecs();
        ExportImplMaps();
        ExportFieldRvas();
        ExportAssembly();
        ExportAssemblyRefs();
        ExportAssemblyFiles();
        ExportExportedTypes();
        ExportManifestResources();
        ExportNestedClasses();
        ExportGenericParams();
        ExportMethodSpecs();
        ExportGenericParamConstraints();

        var tables = new List<TableReport>(Exporter.LastCliTableIndex + 1);
        long recordCount = 0;
        for (int t = 0; t <= Exporter.LastCliTableIndex; t++)
        {
            int rows = Row((TableIndex)t);
            int emitted = _emitted[t];
            recordCount += emitted;
            string name = Exporter.TableNames[t];
            if (rows != emitted)
            {
                string hint = ExportUnexposedHint(t, rows, emitted);
                throw new ExporterException(
                    $"table row count validation failed for {name}({t}): reader rows={rows}, emitted={emitted}{hint}");
            }
            tables.Add(new TableReport
            {
                Name = name,
                Table = t,
                Rows = rows,
                Emitted = emitted,
                RidSource = Exporter.RidSourceFor(t),
            });
        }

        return new AssemblyReport { Assembly = _asm, RecordCount = recordCount, Tables = tables };
    }

    private static string ExportUnexposedHint(int table, int rows, int emitted)
    {
        if (emitted == 0 && rows > 0 && Exporter.RidSourceFor(table) == "none")
        {
            return " (this table is not exposed by the System.Reflection.Metadata public API; exporter refuses to skip rows)";
        }
        return "";
    }

    private ExporterException ContextError(string kind, int table, int rid, Exception ex)
    {
        uint token = ((uint)table << 24) | (uint)rid;
        string detail = ex is ExporterException ? ex.Message : $"{ex.GetType().Name}: {ex.Message}";
        return new ExporterException(
            $"[assembly={_asm.Index} {_asm.IdentityKey} file={_asm.Input.RelativePath}] table={kind}({table}) rid={rid} token=0x{token:X8}: {detail}", ex);
    }

    /// <summary>
    /// Reads one metadata row through the reader API. Any non-<see cref="ExporterException"/>,
    /// non-<see cref="OutOfMemoryException"/> failure (a raw SRM exception such as
    /// BadImageFormatException) is converted into an ExporterException that carries the table
    /// name and RID, so preflight traversals outside Emit() report the same context as record
    /// writes. OutOfMemoryException is never swallowed.
    /// </summary>
    private T Row<T>(string kind, int table, int rid, Func<T> read)
    {
        try
        {
            return read();
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            throw ContextError(kind, table, rid, ex);
        }
    }

    /// <summary>Row-level wrapper for reads that enumerate a parent row's child ranges.</summary>
    private void Row(string kind, int table, int rid, Action read)
    {
        Row<object?>(kind, table, rid, () => { read(); return null; });
    }

    private void Emit(string kind, int table, int rid, Action<Utf8JsonWriter> body)
    {
        Utf8JsonWriter w = _writer.Writer;
        w.WriteStartObject();
        w.WriteString("kind", kind);
        w.WriteNumber("table", table);
        w.WriteNumber("assembly", _asm.Index);
        w.WriteNumber("rid", rid);
        try
        {
            body(w);
            _writer.EndRecord();
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            throw ContextError(kind, table, rid, ex);
        }
        _emitted[table]++;
    }

    private static string Str(MetadataReader reader, StringHandle handle) => AssemblyLoader.Str(reader, handle);

    private static string Hex(byte[] bytes) => AssemblyLoader.Hex(bytes);

    private (int Offset, int Length) BlobLocation(BlobHandle handle)
    {
        if (handle.IsNil)
        {
            return (0, 0);
        }
        return (MetadataTokens.GetHeapOffset(handle), _r.GetBlobReader(handle).Length);
    }

    private static string HandleText(EntityHandle handle)
    {
        if (handle.IsNil)
        {
            return "nil";
        }
        return $"0x{MetadataTokens.GetToken(handle):X8}(table {(int)handle.Kind}, rid {MetadataTokens.GetRowNumber(handle)})";
    }

    // ---------------------------------------------------------------- table 0 Module

    private void ExportModule()
    {
        int rows = Row(TableIndex.Module);
        if (rows != 1)
        {
            throw new ExporterException($"Module table must contain exactly 1 row, reader reports {rows}");
        }
        ModuleDefinition m = _r.GetModuleDefinition();
        Emit("Module", 0, 1, w =>
        {
            Json.Prop(w, "name", Str(_r, m.Name));
            w.WriteNumber("generation", m.Generation);
            Json.Prop(w, "mvid", AssemblyLoader.GuidString(_r, m.Mvid));
            Json.Prop(w, "generationId", AssemblyLoader.GuidString(_r, m.GenerationId));
            Json.Prop(w, "baseGenerationId", AssemblyLoader.GuidString(_r, m.BaseGenerationId));
        });
    }

    // ---------------------------------------------------------------- table 1 TypeRef

    private void ExportTypeRefs()
    {
        int rows = Row(TableIndex.TypeRef);
        for (int rid = 1; rid <= rows; rid++)
        {
            TypeReference tr = _r.GetTypeReference(MetadataTokens.TypeReferenceHandle(rid));
            int row = rid;
            Emit("TypeRef", 1, row, w =>
            {
                Ir.Handle(w, "resolutionScope", tr.ResolutionScope);
                Json.Prop(w, "name", Str(_r, tr.Name));
                Json.Prop(w, "namespace", Str(_r, tr.Namespace));
            });
        }
    }

    // ---------------------------------------------------------------- table 2 TypeDef

    private void ExportTypeDefs()
    {
        int rows = Row(TableIndex.TypeRef + 1); // TableIndex.TypeDef
        int fieldRows = Row(TableIndex.Field);
        int methodRows = Row(TableIndex.MethodDef);
        var fieldStart = new int[rows + 1];
        var fieldCount = new int[rows + 1];
        var methodStart = new int[rows + 1];
        var methodCount = new int[rows + 1];

        int fieldCursor = 1;
        int methodCursor = 1;
        for (int rid = 1; rid <= rows; rid++)
        {
            int fieldStart_ = 0, fieldCount_ = 0, methodStart_ = 0, methodCount_ = 0;
            Row("TypeDef", 2, rid, () =>
            {
                TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(rid));
                int fc = 0;
                int firstField = 0;
                foreach (FieldDefinitionHandle fh in td.GetFields())
                {
                    if (fc == 0)
                    {
                        firstField = MetadataTokens.GetRowNumber(fh);
                    }
                    fc++;
                }
                if (fc > 0 && firstField != fieldCursor)
                {
                    throw new ExporterException($"TypeDef rid {rid}: FieldList is not contiguous (first field rid {firstField}, expected {fieldCursor})");
                }

                int mc = 0;
                int firstMethod = 0;
                foreach (MethodDefinitionHandle mh in td.GetMethods())
                {
                    if (mc == 0)
                    {
                        firstMethod = MetadataTokens.GetRowNumber(mh);
                    }
                    mc++;
                }
                if (mc > 0 && firstMethod != methodCursor)
                {
                    throw new ExporterException($"TypeDef rid {rid}: MethodList is not contiguous (first method rid {firstMethod}, expected {methodCursor})");
                }
                fieldStart_ = fieldCursor;
                fieldCount_ = fc;
                methodStart_ = methodCursor;
                methodCount_ = mc;
            });
            fieldStart[rid] = fieldStart_;
            fieldCount[rid] = fieldCount_;
            methodStart[rid] = methodStart_;
            methodCount[rid] = methodCount_;
            fieldCursor += fieldCount_;
            methodCursor += methodCount_;
        }
        if (fieldCursor - 1 != fieldRows)
        {
            throw new ExporterException($"TypeDef field ranges cover {fieldCursor - 1} fields but Field table has {fieldRows} rows");
        }
        if (methodCursor - 1 != methodRows)
        {
            throw new ExporterException($"TypeDef method ranges cover {methodCursor - 1} methods but MethodDef table has {methodRows} rows");
        }

        for (int rid = 1; rid <= rows; rid++)
        {
            TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(rid));
            int row = rid;
            Emit("TypeDef", 2, row, w =>
            {
                Json.Prop(w, "name", Str(_r, td.Name));
                Json.Prop(w, "namespace", Str(_r, td.Namespace));
                w.WriteNumber("attributes", (int)td.Attributes);
                Ir.Handle(w, "baseType", td.BaseType);
                w.WritePropertyName("fieldRange");
                w.WriteStartObject();
                w.WriteNumber("start", fieldStart[row]);
                w.WriteNumber("count", fieldCount[row]);
                w.WriteEndObject();
                w.WritePropertyName("methodRange");
                w.WriteStartObject();
                w.WriteNumber("start", methodStart[row]);
                w.WriteNumber("count", methodCount[row]);
                w.WriteEndObject();
            });
        }
    }

    // ---------------------------------------------------------------- table 4 Field

    private void ExportFields()
    {
        int rows = Row(TableIndex.Field);
        for (int rid = 1; rid <= rows; rid++)
        {
            FieldDefinition fd = _r.GetFieldDefinition(MetadataTokens.FieldDefinitionHandle(rid));
            (int off, int len) = BlobLocation(fd.Signature);
            int row = rid;
            Emit("Field", 4, row, w =>
            {
                Json.Prop(w, "name", Str(_r, fd.Name));
                w.WriteNumber("attributes", (int)fd.Attributes);
                TypeNode type = fd.DecodeSignature(_types, null);
                Ir.Type(w, "signature", type);
                w.WriteNumber("signatureBlobOffset", off);
                w.WriteNumber("signatureBlobLength", len);
            });
        }
    }

    // ---------------------------------------------------------------- table 6 MethodDef

    private void ExportMethodDefs()
    {
        int rows = Row(TableIndex.MethodDef);
        int paramRows = Row(TableIndex.Param);
        var paramStart = new int[rows + 1];
        var paramCount = new int[rows + 1];
        int paramCursor = 1;
        for (int rid = 1; rid <= rows; rid++)
        {
            MethodDefinition md = Row("MethodDef", 6, rid,
                () => _r.GetMethodDefinition(MetadataTokens.MethodDefinitionHandle(rid)));
            int pc = 0;
            int firstParam = 0;
            foreach (ParameterHandle ph in Row("MethodDef", 6, rid, () => md.GetParameters()))
            {
                if (pc == 0)
                {
                    firstParam = MetadataTokens.GetRowNumber(ph);
                }
                pc++;
            }
            if (pc > 0 && firstParam != paramCursor)
            {
                throw new ExporterException($"MethodDef rid {rid}: ParamList is not contiguous (first param rid {firstParam}, expected {paramCursor})");
            }
            paramStart[rid] = paramCursor;
            paramCount[rid] = pc;
            paramCursor += pc;
        }
        if (paramCursor - 1 != paramRows)
        {
            throw new ExporterException($"MethodDef param ranges cover {paramCursor - 1} params but Param table has {paramRows} rows");
        }

        for (int rid = 1; rid <= rows; rid++)
        {
            MethodDefinition md = _r.GetMethodDefinition(MetadataTokens.MethodDefinitionHandle(rid));
            (int off, int len) = BlobLocation(md.Signature);
            int row = rid;
            Emit("MethodDef", 6, row, w =>
            {
                Json.Prop(w, "name", Str(_r, md.Name));
                w.WriteNumber("attributes", (int)md.Attributes);
                w.WriteNumber("implAttributes", (int)md.ImplAttributes);
                MethodSignature<TypeNode> sig = md.DecodeSignature(_types, null);
                Ir.MethodSignature(w, "signature", MethodSignatureNode.From(sig));
                w.WriteNumber("signatureBlobOffset", off);
                w.WriteNumber("signatureBlobLength", len);
                w.WritePropertyName("paramRange");
                w.WriteStartObject();
                w.WriteNumber("start", paramStart[row]);
                w.WriteNumber("count", paramCount[row]);
                w.WriteEndObject();
            });
        }
    }

    // ---------------------------------------------------------------- table 8 Param

    private void ExportParams()
    {
        int rows = Row(TableIndex.Param);
        for (int rid = 1; rid <= rows; rid++)
        {
            Parameter p = _r.GetParameter(MetadataTokens.ParameterHandle(rid));
            int row = rid;
            Emit("Param", 8, row, w =>
            {
                w.WriteNumber("sequence", p.SequenceNumber);
                w.WriteNumber("attributes", (int)p.Attributes);
                Json.Prop(w, "name", Str(_r, p.Name));
            });
        }
    }

    // ---------------------------------------------------------------- table 9 InterfaceImpl (normalized)

    private void ExportInterfaceImpls()
    {
        int typeRows = Row(TableIndex.TypeDef);
        int cursor = 1;
        for (int typeRid = 1; typeRid <= typeRows; typeRid++)
        {
            TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(typeRid));
            foreach (InterfaceImplementationHandle ih in td.GetInterfaceImplementations())
            {
                InterfaceImplementation impl = _r.GetInterfaceImplementation(ih);
                int rid = cursor++;
                Emit("InterfaceImpl", 9, rid, w =>
                {
                    Ir.Handle(w, "parentType", (EntityHandle)MetadataTokens.TypeDefinitionHandle(typeRid));
                    Ir.Handle(w, "interface", impl.Interface);
                });
            }
        }
    }

    // ---------------------------------------------------------------- table 10 MemberRef

    private void ExportMemberRefs()
    {
        int rows = Row(TableIndex.MemberRef);
        for (int rid = 1; rid <= rows; rid++)
        {
            MemberReference mr = _r.GetMemberReference(MetadataTokens.MemberReferenceHandle(rid));
            (int off, int len) = BlobLocation(mr.Signature);
            MemberReferenceKind kind = mr.GetKind();
            int row = rid;
            Emit("MemberRef", 10, row, w =>
            {
                Ir.Handle(w, "parent", mr.Parent);
                Json.Prop(w, "name", Str(_r, mr.Name));
                switch (kind)
                {
                    case MemberReferenceKind.Method:
                        {
                            w.WriteString("signatureKind", "method");
                            MethodSignature<TypeNode> sig = mr.DecodeMethodSignature(_types, null);
                            Ir.MethodSignature(w, "signature", MethodSignatureNode.From(sig));
                            break;
                        }
                    case MemberReferenceKind.Field:
                        {
                            w.WriteString("signatureKind", "field");
                            TypeNode type = mr.DecodeFieldSignature(_types, null);
                            Ir.Type(w, "signature", type);
                            break;
                        }
                    default:
                        throw new ExporterException($"unsupported MemberRef kind {(int)kind}");
                }
                w.WriteNumber("signatureBlobOffset", off);
                w.WriteNumber("signatureBlobLength", len);
            });
        }
    }

    // ---------------------------------------------------------------- table 11 Constant

    private void ExportConstants()
    {
        int rows = Row(TableIndex.Constant);
        for (int rid = 1; rid <= rows; rid++)
        {
            Constant c = _r.GetConstant(MetadataTokens.ConstantHandle(rid));
            int row = rid;
            Emit("Constant", 11, row, w =>
            {
                Ir.Handle(w, "parent", c.Parent);
                ConstantWriter.Write(w, _r, c);
            });
        }
    }

    // ---------------------------------------------------------------- table 12 CustomAttribute

    private void ExportCustomAttributes()
    {
        int rows = Row(TableIndex.CustomAttribute);
        for (int rid = 1; rid <= rows; rid++)
        {
            CustomAttribute ca = _r.GetCustomAttribute(MetadataTokens.CustomAttributeHandle(rid));
            byte[] raw = AssemblyLoader.BlobBytes(_r, ca.Value);
            int blobOffset = ca.Value.IsNil ? 0 : MetadataTokens.GetHeapOffset(ca.Value);
            int blobLen = raw.Length;
            string sha = Hex(SHA256.HashData(raw));
            string ctorText = HandleText(ca.Constructor);
            int row = rid;
            Emit("CustomAttribute", 12, row, w =>
            {
                Ir.Handle(w, "parent", ca.Parent);
                Ir.Handle(w, "constructor", ca.Constructor);
                w.WriteNumber("blobOffset", blobOffset);
                w.WriteNumber("blobLength", blobLen);
                w.WriteString("blobSha256", sha);
                w.WritePropertyName("value");
                try
                {
                    CustomAttributeValue<TypeNode> decoded = ca.DecodeValue(_attrTypes);
                    _caWriter.WriteValue(w, decoded);
                }
                catch (Exception ex) when (ex is not OutOfMemoryException)
                {
                    string detail = ex is ExporterException ? ex.Message : $"{ex.GetType().Name}: {ex.Message}";
                    throw new ExporterException(
                        $"custom attribute constructor={ctorText} blobOffset=0x{blobOffset:X} blobLength={blobLen}: {detail}", ex);
                }
            });
        }
    }

    // ---------------------------------------------------------------- table 13 FieldMarshal (normalized)

    private void ExportFieldMarshals()
    {
        int fieldRows = Row(TableIndex.Field);
        int paramRows = Row(TableIndex.Param);
        int max = Math.Max(fieldRows, paramRows);
        int cursor = 1;
        for (int r = 1; r <= max; r++)
        {
            if (r <= fieldRows)
            {
                FieldDefinition fd = _r.GetFieldDefinition(MetadataTokens.FieldDefinitionHandle(r));
                BlobHandle blob = fd.GetMarshallingDescriptor();
                if (!blob.IsNil)
                {
                    int rid = cursor++;
                    EmitFieldMarshal((EntityHandle)MetadataTokens.FieldDefinitionHandle(r), blob, rid);
                }
            }
            if (r <= paramRows)
            {
                Parameter p = _r.GetParameter(MetadataTokens.ParameterHandle(r));
                BlobHandle blob = p.GetMarshallingDescriptor();
                if (!blob.IsNil)
                {
                    int rid = cursor++;
                    EmitFieldMarshal((EntityHandle)MetadataTokens.ParameterHandle(r), blob, rid);
                }
            }
        }
    }

    private void EmitFieldMarshal(EntityHandle parent, BlobHandle blob, int rid)
    {
        byte[] raw = AssemblyLoader.BlobBytes(_r, blob);
        (int off, int len) = BlobLocation(blob);
        Emit("FieldMarshal", 13, rid, w =>
        {
            Ir.Handle(w, "parent", parent);
            w.WriteNumber("marshalBlobOffset", off);
            w.WriteNumber("marshalBlobLength", len);
            w.WriteString("marshalBlobHex", Hex(raw));
            w.WriteNumber("nativeType", raw.Length > 0 ? raw[0] : -1);
        });
    }

    // ---------------------------------------------------------------- table 14 DeclSecurity

    private void ExportDeclSecurity()
    {
        int rows = Row(TableIndex.DeclSecurity);
        for (int rid = 1; rid <= rows; rid++)
        {
            DeclarativeSecurityAttribute dsa =
                _r.GetDeclarativeSecurityAttribute(MetadataTokens.DeclarativeSecurityAttributeHandle(rid));
            byte[] raw = AssemblyLoader.BlobBytes(_r, dsa.PermissionSet);
            (int off, int len) = BlobLocation(dsa.PermissionSet);
            int row = rid;
            int action = (int)dsa.Action;
            Emit("DeclSecurity", 14, row, w =>
            {
                Ir.Handle(w, "parent", dsa.Parent);
                w.WriteNumber("action", action);
                w.WriteString("actionName", SecurityActionName(action));
                w.WriteNumber("permissionSetOffset", off);
                w.WriteNumber("permissionSetLength", len);
                w.WriteString("permissionSetHex", Hex(raw));
            });
        }
    }

    private static string SecurityActionName(int action) => action switch
    {
        2 => "Demand",
        3 => "Assert",
        4 => "Deny",
        5 => "PermitOnly",
        6 => "LinkDemand",
        7 => "InheritanceDemand",
        8 => "RequestMinimum",
        9 => "RequestOptional",
        10 => "RequestRefuse",
        _ => "Unknown",
    };

    // ---------------------------------------------------------------- table 15 ClassLayout (normalized)

    private void ExportClassLayouts()
    {
        int typeRows = Row(TableIndex.TypeDef);
        int cursor = 1;
        for (int typeRid = 1; typeRid <= typeRows; typeRid++)
        {
            TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(typeRid));
            TypeLayout layout = td.GetLayout();
            if (!layout.IsDefault)
            {
                int rid = cursor++;
                Emit("ClassLayout", 15, rid, w =>
                {
                    Ir.Handle(w, "parent", (EntityHandle)MetadataTokens.TypeDefinitionHandle(typeRid));
                    w.WriteNumber("packingSize", layout.PackingSize);
                    w.WriteNumber("size", layout.Size);
                });
            }
        }
        int rows = Row(TableIndex.ClassLayout);
        if (cursor - 1 != rows)
        {
            throw new ExporterException(
                $"ClassLayout rows={rows} but {cursor - 1} TypeDefs report non-default layout; " +
                "a ClassLayout row with packingSize=0,size=0 cannot be distinguished through TypeDefinition.GetLayout()");
        }
    }

    // ---------------------------------------------------------------- table 16 FieldLayout (normalized)

    private void ExportFieldLayouts()
    {
        int fieldRows = Row(TableIndex.Field);
        int cursor = 1;
        for (int fieldRid = 1; fieldRid <= fieldRows; fieldRid++)
        {
            FieldDefinition fd = _r.GetFieldDefinition(MetadataTokens.FieldDefinitionHandle(fieldRid));
            int offset = fd.GetOffset();
            if (offset >= 0)
            {
                int rid = cursor++;
                Emit("FieldLayout", 16, rid, w =>
                {
                    Ir.Handle(w, "parent", (EntityHandle)MetadataTokens.FieldDefinitionHandle(fieldRid));
                    w.WriteNumber("offset", offset);
                });
            }
        }
        int rows = Row(TableIndex.FieldLayout);
        if (cursor - 1 != rows)
        {
            throw new ExporterException(
                $"FieldLayout rows={rows} but {cursor - 1} fields report GetOffset() >= 0 (unexpected negative/absent offset sentinel)");
        }
    }

    // ---------------------------------------------------------------- table 17 StandAloneSig

    private void ExportStandAloneSigs()
    {
        int rows = Row(TableIndex.StandAloneSig);
        for (int rid = 1; rid <= rows; rid++)
        {
            StandaloneSignature sig = _r.GetStandaloneSignature(MetadataTokens.StandaloneSignatureHandle(rid));
            (int off, int len) = BlobLocation(sig.Signature);
            StandaloneSignatureKind kind = sig.GetKind();
            int row = rid;
            Emit("StandAloneSig", 17, row, w =>
            {
                switch (kind)
                {
                    case StandaloneSignatureKind.Method:
                        {
                            w.WriteString("signatureKind", "method");
                            MethodSignature<TypeNode> ms = sig.DecodeMethodSignature(_types, null);
                            Ir.MethodSignature(w, "signature", MethodSignatureNode.From(ms));
                            w.WriteNumber("signatureBlobOffset", off);
                            w.WriteNumber("signatureBlobLength", len);
                            break;
                        }
                    case StandaloneSignatureKind.LocalVariables:
                        {
                            BlobReader br = _r.GetBlobReader(sig.Signature);
                            if (br.Length < 1)
                            {
                                throw new ExporterException("local variable signature blob is empty");
                            }
                            int header = br.ReadByte();
                            int callingConvention = header & 0x0F;
                            ImmutableArray<TypeNode> locals = sig.DecodeLocalSignature(_types, null);
                            w.WriteString("signatureKind", "locals");
                            w.WriteNumber("header", header);
                            w.WriteNumber("callingConvention", callingConvention);
                            w.WriteString("callingConventionName", Ir.CallingConventionName(callingConvention));
                            w.WritePropertyName("locals");
                            w.WriteStartArray();
                            foreach (TypeNode local in locals)
                            {
                                Ir.TypeValue(w, local);
                            }
                            w.WriteEndArray();
                            w.WriteNumber("signatureBlobOffset", off);
                            w.WriteNumber("signatureBlobLength", len);
                            break;
                        }
                    default:
                        throw new ExporterException($"unsupported StandAloneSig kind {(int)kind}");
                }
            });
        }
    }

    // ---------------------------------------------------------------- table 18 EventMap (normalized)

    private void ExportEventMaps()
    {
        int cursor = 1;
        foreach (TypeDefinitionHandle th in _r.GetTypesWithEvents())
        {
            TypeDefinition td = _r.GetTypeDefinition(th);
            var events = new List<EntityHandle>();
            foreach (EventDefinitionHandle eh in td.GetEvents())
            {
                events.Add(eh);
            }
            int rid = cursor++;
            Emit("EventMap", 18, rid, w =>
            {
                Ir.Handle(w, "parent", (EntityHandle)th);
                Ir.Handles(w, "events", events);
            });
        }
        int rows = Row(TableIndex.EventMap);
        if (cursor - 1 != rows)
        {
            throw new ExporterException($"EventMap rows={rows} but GetTypesWithEvents() yielded {cursor - 1} rows");
        }
    }

    // ---------------------------------------------------------------- table 20 Event

    private void ExportEvents()
    {
        int rows = Row(TableIndex.Event);
        for (int rid = 1; rid <= rows; rid++)
        {
            EventDefinition ev = _r.GetEventDefinition(MetadataTokens.EventDefinitionHandle(rid));
            EventAccessors acc = ev.GetAccessors();
            var others = acc.Others.IsDefault ? Array.Empty<MethodDefinitionHandle>() : acc.Others.ToArray();
            int row = rid;
            Emit("Event", 20, row, w =>
            {
                Json.Prop(w, "name", Str(_r, ev.Name));
                w.WriteNumber("attributes", (int)ev.Attributes);
                Ir.Handle(w, "type", ev.Type);
                w.WritePropertyName("accessors");
                w.WriteStartObject();
                Ir.Handle(w, "adder", acc.Adder);
                Ir.Handle(w, "remover", acc.Remover);
                Ir.Handle(w, "raiser", acc.Raiser);
                Ir.Handles(w, "others", others.Select(h => (EntityHandle)h));
                w.WriteEndObject();
            });
        }
    }

    // ---------------------------------------------------------------- table 21 PropertyMap (normalized)

    private void ExportPropertyMaps()
    {
        int cursor = 1;
        foreach (TypeDefinitionHandle th in _r.GetTypesWithProperties())
        {
            TypeDefinition td = _r.GetTypeDefinition(th);
            var properties = new List<EntityHandle>();
            foreach (PropertyDefinitionHandle ph in td.GetProperties())
            {
                properties.Add(ph);
            }
            int rid = cursor++;
            Emit("PropertyMap", 21, rid, w =>
            {
                Ir.Handle(w, "parent", (EntityHandle)th);
                Ir.Handles(w, "properties", properties);
            });
        }
        int rows = Row(TableIndex.PropertyMap);
        if (cursor - 1 != rows)
        {
            throw new ExporterException($"PropertyMap rows={rows} but GetTypesWithProperties() yielded {cursor - 1} rows");
        }
    }

    // ---------------------------------------------------------------- table 23 Property

    private void ExportProperties()
    {
        int rows = Row(TableIndex.Property);
        for (int rid = 1; rid <= rows; rid++)
        {
            PropertyDefinition pd = _r.GetPropertyDefinition(MetadataTokens.PropertyDefinitionHandle(rid));
            PropertyAccessors acc = pd.GetAccessors();
            var others = acc.Others.IsDefault ? Array.Empty<MethodDefinitionHandle>() : acc.Others.ToArray();
            int row = rid;
            Emit("Property", 23, row, w =>
            {
                Json.Prop(w, "name", Str(_r, pd.Name));
                w.WriteNumber("attributes", (int)pd.Attributes);
                MethodSignature<TypeNode> sig = pd.DecodeSignature(_types, null);
                Ir.MethodSignature(w, "signature", MethodSignatureNode.From(sig));
                w.WritePropertyName("accessors");
                w.WriteStartObject();
                Ir.Handle(w, "getter", acc.Getter);
                Ir.Handle(w, "setter", acc.Setter);
                Ir.Handles(w, "others", others.Select(h => (EntityHandle)h));
                w.WriteEndObject();
            });
        }
    }

    // ---------------------------------------------------------------- table 24 MethodSemantics (normalized)

    private void ExportMethodSemantics()
    {
        int eventRows = Row(TableIndex.Event);
        int propRows = Row(TableIndex.Property);
        int max = Math.Max(eventRows, propRows);
        int cursor = 1;
        for (int r = 1; r <= max; r++)
        {
            if (r <= eventRows)
            {
                EventDefinition ev = _r.GetEventDefinition(MetadataTokens.EventDefinitionHandle(r));
                EventAccessors acc = ev.GetAccessors();
                EntityHandle association = MetadataTokens.EventDefinitionHandle(r);
                EmitOneSemantics(ref cursor, association, acc.Adder, 0x0008, "AddOn");
                EmitOneSemantics(ref cursor, association, acc.Remover, 0x0010, "RemoveOn");
                EmitOneSemantics(ref cursor, association, acc.Raiser, 0x0020, "Fire");
                if (!acc.Others.IsDefault)
                {
                    foreach (MethodDefinitionHandle mh in acc.Others)
                    {
                        EmitOneSemantics(ref cursor, association, mh, 0x0004, "Other");
                    }
                }
            }
            if (r <= propRows)
            {
                PropertyDefinition pd = _r.GetPropertyDefinition(MetadataTokens.PropertyDefinitionHandle(r));
                PropertyAccessors acc = pd.GetAccessors();
                EntityHandle association = MetadataTokens.PropertyDefinitionHandle(r);
                EmitOneSemantics(ref cursor, association, acc.Getter, 0x0002, "Getter");
                EmitOneSemantics(ref cursor, association, acc.Setter, 0x0001, "Setter");
                if (!acc.Others.IsDefault)
                {
                    foreach (MethodDefinitionHandle mh in acc.Others)
                    {
                        EmitOneSemantics(ref cursor, association, mh, 0x0004, "Other");
                    }
                }
            }
        }
    }

    private void EmitOneSemantics(ref int cursor, EntityHandle association, MethodDefinitionHandle method, int semantics, string name)
    {
        if (method.IsNil)
        {
            return;
        }
        int rid = cursor++;
        Emit("MethodSemantics", 24, rid, w =>
        {
            Ir.Handle(w, "association", association);
            Ir.Handle(w, "method", method);
            w.WriteNumber("semantics", semantics);
            w.WriteString("semanticsName", name);
        });
    }

    // ---------------------------------------------------------------- table 25 MethodImpl (normalized)

    private void ExportMethodImpls()
    {
        int typeRows = Row(TableIndex.TypeDef);
        int cursor = 1;
        for (int typeRid = 1; typeRid <= typeRows; typeRid++)
        {
            TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(typeRid));
            foreach (MethodImplementationHandle mih in td.GetMethodImplementations())
            {
                MethodImplementation impl = _r.GetMethodImplementation(mih);
                int rid = cursor++;
                Emit("MethodImpl", 25, rid, w =>
                {
                    Ir.Handle(w, "declaringType", impl.Type);
                    Ir.Handle(w, "methodBody", impl.MethodBody);
                    Ir.Handle(w, "methodDeclaration", impl.MethodDeclaration);
                });
            }
        }
    }

    // ---------------------------------------------------------------- table 26 ModuleRef

    private void ExportModuleRefs()
    {
        int rows = Row(TableIndex.ModuleRef);
        for (int rid = 1; rid <= rows; rid++)
        {
            ModuleReference mr = _r.GetModuleReference(MetadataTokens.ModuleReferenceHandle(rid));
            int row = rid;
            Emit("ModuleRef", 26, row, w =>
            {
                Json.Prop(w, "name", Str(_r, mr.Name));
            });
        }
    }

    // ---------------------------------------------------------------- table 27 TypeSpec

    private void ExportTypeSpecs()
    {
        int rows = Row(TableIndex.TypeSpec);
        for (int rid = 1; rid <= rows; rid++)
        {
            TypeSpecification ts = _r.GetTypeSpecification(MetadataTokens.TypeSpecificationHandle(rid));
            (int off, int len) = BlobLocation(ts.Signature);
            int row = rid;
            Emit("TypeSpec", 27, row, w =>
            {
                TypeNode node = ts.DecodeSignature(_types, null);
                Ir.Type(w, "signature", node);
                w.WriteNumber("signatureBlobOffset", off);
                w.WriteNumber("signatureBlobLength", len);
            });
        }
    }

    // ---------------------------------------------------------------- table 28 ImplMap (normalized)

    private void ExportImplMaps()
    {
        int methodRows = Row(TableIndex.MethodDef);
        int cursor = 1;
        for (int rid = 1; rid <= methodRows; rid++)
        {
            MethodDefinition md = _r.GetMethodDefinition(MetadataTokens.MethodDefinitionHandle(rid));
            MethodImport imp = md.GetImport();
            if (imp.Name.IsNil && imp.Module.IsNil && (int)imp.Attributes == 0)
            {
                continue;
            }
            int mapRid = cursor++;
            int methodRid = rid;
            Emit("ImplMap", 28, mapRid, w =>
            {
                Ir.Handle(w, "memberForwarded", (EntityHandle)MetadataTokens.MethodDefinitionHandle(methodRid));
                Json.Prop(w, "importName", Str(_r, imp.Name));
                Ir.Handle(w, "importScope", (EntityHandle)imp.Module);
                w.WriteNumber("attributes", (int)imp.Attributes);
            });
        }
        int rows = Row(TableIndex.ImplMap);
        if (cursor - 1 != rows)
        {
            throw new ExporterException(
                $"ImplMap rows={rows} but {cursor - 1} methods report a MethodImport; " +
                "ImplMap rows whose MemberForwarded is a Field are not exposed by System.Reflection.Metadata");
        }
    }

    // ---------------------------------------------------------------- table 29 FieldRva (normalized)

    private void ExportFieldRvas()
    {
        int fieldRows = Row(TableIndex.Field);
        int cursor = 1;
        for (int fieldRid = 1; fieldRid <= fieldRows; fieldRid++)
        {
            FieldDefinition fd = _r.GetFieldDefinition(MetadataTokens.FieldDefinitionHandle(fieldRid));
            int rva = fd.GetRelativeVirtualAddress();
            // System.Reflection.Metadata returns 0 when a field has no FieldRva row. A real data
            // RVA of 0 is not representable in a mapped PE image, so 0 is the absent sentinel.
            if (rva > 0)
            {
                int rid = cursor++;
                Emit("FieldRva", 29, rid, w =>
                {
                    Ir.Handle(w, "parent", (EntityHandle)MetadataTokens.FieldDefinitionHandle(fieldRid));
                    w.WriteNumber("rva", rva);
                });
            }
        }
        int rows = Row(TableIndex.FieldRva);
        if (cursor - 1 != rows)
        {
            throw new ExporterException(
                $"FieldRva rows={rows} but {cursor - 1} fields report GetRelativeVirtualAddress() > 0 (unexpected absent-value sentinel; a FieldRva row with RVA 0 cannot be distinguished through the public API)");
        }
    }

    // ---------------------------------------------------------------- table 32 Assembly

    private void ExportAssembly()
    {
        int rows = Row(TableIndex.Assembly);
        if (rows > 1)
        {
            throw new ExporterException($"Assembly table has {rows} rows; at most one is valid per winmd");
        }
        if (rows == 0)
        {
            return;
        }
        AssemblyDefinition a = _r.GetAssemblyDefinition();
        AssemblyIdentity id = _asm.Identity;
        Emit("Assembly", 32, 1, w =>
        {
            Json.Prop(w, "name", id.Name);
            Json.Prop(w, "version", id.Version);
            Json.Prop(w, "culture", id.Culture);
            w.WriteNumber("flags", id.Flags);
            w.WriteNumber("hashAlgorithm", id.HashAlgorithm);
            Json.Prop(w, "publicKeyHex", id.PublicKeyHex);
            Json.Prop(w, "publicKeyToken", id.PublicKeyToken);
        });
        _ = a;
    }

    // ---------------------------------------------------------------- table 35 AssemblyRef

    private void ExportAssemblyRefs()
    {
        int rows = Row(TableIndex.AssemblyRef);
        for (int rid = 1; rid <= rows; rid++)
        {
            AssemblyReference ar = _r.GetAssemblyReference(MetadataTokens.AssemblyReferenceHandle(rid));
            byte[] raw = AssemblyLoader.BlobBytes(_r, ar.PublicKeyOrToken);
            int flags = (int)ar.Flags;
            bool hasPublicKey = (flags & 0x0001) != 0;
            string token = hasPublicKey ? AssemblyLoader.ComputePublicKeyToken(raw) : Hex(raw);
            byte[] hashValue = AssemblyLoader.BlobBytes(_r, ar.HashValue);
            string name = Str(_r, ar.Name);
            string version = AssemblyLoader.FormatVersion(ar.Version);
            string culture = Str(_r, ar.Culture);
            string rawHex = Hex(raw);
            string hashHex = Hex(hashValue);
            int row = rid;
            Emit("AssemblyRef", 35, row, w =>
            {
                Json.Prop(w, "name", name);
                Json.Prop(w, "version", version);
                Json.Prop(w, "culture", culture);
                w.WriteNumber("flags", flags);
                w.WriteBoolean("hasPublicKey", hasPublicKey);
                Json.Prop(w, "publicKeyOrTokenHex", rawHex);
                Json.Prop(w, "publicKeyToken", token);
                Json.Prop(w, "hashValueHex", hashHex);
            });
        }
    }

    // ---------------------------------------------------------------- table 38 File (AssemblyFile)

    private void ExportAssemblyFiles()
    {
        int rows = Row(TableIndex.File);
        for (int rid = 1; rid <= rows; rid++)
        {
            AssemblyFile af = _r.GetAssemblyFile(MetadataTokens.AssemblyFileHandle(rid));
            byte[] hashValue = AssemblyLoader.BlobBytes(_r, af.HashValue);
            string name = Str(_r, af.Name);
            string hashHex = Hex(hashValue);
            int row = rid;
            Emit("AssemblyFile", 38, row, w =>
            {
                Json.Prop(w, "name", name);
                Json.Prop(w, "hashValueHex", hashHex);
                w.WriteBoolean("containsMetadata", af.ContainsMetadata);
            });
        }
    }

    // ---------------------------------------------------------------- table 39 ExportedType

    private void ExportExportedTypes()
    {
        int rows = Row(TableIndex.ExportedType);
        for (int rid = 1; rid <= rows; rid++)
        {
            ExportedType et = _r.GetExportedType(MetadataTokens.ExportedTypeHandle(rid));
            string name = Str(_r, et.Name);
            string ns = Str(_r, et.Namespace);
            int attributes = (int)et.Attributes;
            EntityHandle impl = et.Implementation;
            bool forwarder = et.IsForwarder;
            int row = rid;
            Emit("ExportedType", 39, row, w =>
            {
                Json.Prop(w, "name", name);
                Json.Prop(w, "namespace", ns);
                w.WriteNumber("attributes", attributes);
                Ir.Handle(w, "implementation", impl);
                w.WriteBoolean("isForwarder", forwarder);
            });
        }
    }

    // ---------------------------------------------------------------- table 40 ManifestResource

    private void ExportManifestResources()
    {
        int rows = Row(TableIndex.ManifestResource);
        for (int rid = 1; rid <= rows; rid++)
        {
            ManifestResource mr = _r.GetManifestResource(MetadataTokens.ManifestResourceHandle(rid));
            string name = Str(_r, mr.Name);
            int attributes = (int)mr.Attributes;
            long offset = mr.Offset;
            EntityHandle impl = mr.Implementation;
            int row = rid;
            Emit("ManifestResource", 40, row, w =>
            {
                Json.Prop(w, "name", name);
                w.WriteNumber("attributes", attributes);
                w.WriteNumber("offset", offset);
                Ir.Handle(w, "implementation", impl);
            });
        }
    }

    // ---------------------------------------------------------------- table 41 NestedClass (normalized)

    private void ExportNestedClasses()
    {
        int typeRows = Row(TableIndex.TypeDef);
        int cursor = 1;
        for (int typeRid = 1; typeRid <= typeRows; typeRid++)
        {
            TypeDefinition td = _r.GetTypeDefinition(MetadataTokens.TypeDefinitionHandle(typeRid));
            TypeDefinitionHandle declaring = td.GetDeclaringType();
            if (!declaring.IsNil)
            {
                int rid = cursor++;
                Emit("NestedClass", 41, rid, w =>
                {
                    Ir.Handle(w, "nested", (EntityHandle)MetadataTokens.TypeDefinitionHandle(typeRid));
                    Ir.Handle(w, "enclosing", (EntityHandle)declaring);
                });
            }
        }
    }

    // ---------------------------------------------------------------- table 42 GenericParam

    private void ExportGenericParams()
    {
        int rows = Row(TableIndex.GenericParam);
        for (int rid = 1; rid <= rows; rid++)
        {
            GenericParameter gp = _r.GetGenericParameter(MetadataTokens.GenericParameterHandle(rid));
            int row = rid;
            Emit("GenericParam", 42, row, w =>
            {
                Ir.Handle(w, "parent", gp.Parent);
                w.WriteNumber("index", gp.Index);
                w.WriteNumber("attributes", (int)gp.Attributes);
                Json.Prop(w, "name", Str(_r, gp.Name));
            });
        }
    }

    // ---------------------------------------------------------------- table 43 MethodSpec

    private void ExportMethodSpecs()
    {
        int rows = Row(TableIndex.MethodSpec);
        for (int rid = 1; rid <= rows; rid++)
        {
            MethodSpecification ms = _r.GetMethodSpecification(MetadataTokens.MethodSpecificationHandle(rid));
            (int off, int len) = BlobLocation(ms.Signature);
            int row = rid;
            Emit("MethodSpec", 43, row, w =>
            {
                Ir.Handle(w, "method", ms.Method);
                ImmutableArray<TypeNode> args = ms.DecodeSignature(_types, null);
                w.WritePropertyName("arguments");
                w.WriteStartArray();
                foreach (TypeNode arg in args)
                {
                    Ir.TypeValue(w, arg);
                }
                w.WriteEndArray();
                w.WriteNumber("signatureBlobOffset", off);
                w.WriteNumber("signatureBlobLength", len);
            });
        }
    }

    // ---------------------------------------------------------------- table 44 GenericParamConstraint

    private void ExportGenericParamConstraints()
    {
        int rows = Row(TableIndex.GenericParamConstraint);
        for (int rid = 1; rid <= rows; rid++)
        {
            GenericParameterConstraint gpc =
                _r.GetGenericParameterConstraint(MetadataTokens.GenericParameterConstraintHandle(rid));
            int row = rid;
            Emit("GenericParamConstraint", 44, row, w =>
            {
                Ir.Handle(w, "owner", (EntityHandle)gpc.Parameter);
                Ir.Handle(w, "type", gpc.Type);
            });
        }
    }
}
