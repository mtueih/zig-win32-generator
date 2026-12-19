// SPDX-License-Identifier: ISC
using System.Reflection.Metadata;
using System.Buffers;
using System.Text.Json;

namespace WinmdExporter;

/// <summary>Streams one compact JSON object per line to the records file.</summary>
internal sealed class RecordWriter : IDisposable
{
    private readonly FileStream _stream;
    private readonly ArrayBufferWriter<byte> _buffer = new(512);
    private readonly Utf8JsonWriter _writer;
    private bool _disposed;

    public long TotalRecords { get; private set; }

    public RecordWriter(string path)
    {
        _stream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20);
        _writer = new Utf8JsonWriter(_buffer, Json.CompactOptions);
    }

    public Utf8JsonWriter Writer => _writer;

    public void EndRecord()
    {
        _writer.WriteEndObject();
        _writer.Flush();
        _stream.Write(_buffer.WrittenSpan);
        _stream.WriteByte((byte)'\n');
        TotalRecords++;
        _buffer.Clear();
        _writer.Reset(_buffer);
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        _writer.Flush();
        _writer.Dispose();
        _stream.Flush();
        _stream.Dispose();
    }
}

internal sealed class TableReport
{
    public required string Name { get; init; }
    public required int Table { get; init; }
    public required int Rows { get; init; }
    public required int Emitted { get; init; }
    public required string RidSource { get; init; }
}

internal sealed class AssemblyReport
{
    public required OpenedAssembly Assembly { get; init; }
    public required long RecordCount { get; init; }
    public required List<TableReport> Tables { get; init; }
}

internal static class Exporter
{
    public const string FormatName = "winmd-ir";
    public const int SchemaVersion = 2;
    public const int FormatVersion = 2;
    public const int LastCliTableIndex = 44;

    // ECMA-335 table names for tables 0..44 and the portable-PDB debug tables 48..55.
    public static readonly string[] TableNames =
    {
        "Module", "TypeRef", "TypeDef", "FieldPtr", "Field", "MethodPtr", "MethodDef", "ParamPtr", "Param",
        "InterfaceImpl", "MemberRef", "Constant", "CustomAttribute", "FieldMarshal", "DeclSecurity", "ClassLayout",
        "FieldLayout", "StandAloneSig", "EventMap", "EventPtr", "Event", "PropertyMap", "PropertyPtr", "Property",
        "MethodSemantics", "MethodImpl", "ModuleRef", "TypeSpec", "ImplMap", "FieldRva", "EncLog", "EncMap",
        "Assembly", "AssemblyProcessor", "AssemblyOS", "AssemblyRef", "AssemblyRefProcessor", "AssemblyRefOS",
        "File", "ExportedType", "ManifestResource", "NestedClass", "GenericParam", "MethodSpec", "GenericParamConstraint",
    };

    public static readonly string[] DebugTableNames =
    {
        "Document", "MethodDebugInformation", "LocalScope", "LocalVariable", "LocalConstant", "ImportScope",
        "StateMachineMethod", "CustomDebugInformation",
    };

    private static readonly HashSet<int> NormalizedTables = new()
    {
        9,  // InterfaceImpl
        13, // FieldMarshal
        15, // ClassLayout
        16, // FieldLayout
        18, // EventMap
        21, // PropertyMap
        24, // MethodSemantics
        25, // MethodImpl
        28, // ImplMap
        29, // FieldRva
        41, // NestedClass
    };

    private static readonly HashSet<int> UnexposedTables = new()
    {
        3,  // FieldPtr
        5,  // MethodPtr
        7,  // ParamPtr
        19, // EventPtr
        22, // PropertyPtr
        30, // EncLog
        31, // EncMap
        33, // AssemblyProcessor
        34, // AssemblyOS
        36, // AssemblyRefProcessor
        37, // AssemblyRefOS
    };

    public static string RidSourceFor(int table)
    {
        if (UnexposedTables.Contains(table))
        {
            return "none";
        }
        return NormalizedTables.Contains(table) ? "normalized" : "exact";
    }

    public static string TableName(int table) =>
        table >= 0 && table < TableNames.Length ? TableNames[table] : $"Table{table}";

    public static List<AssemblyReport> Export(string manifestPath, string outDir)
    {
        InputManifest manifest = InputManifest.Load(manifestPath);
        List<OpenedAssembly> opened = AssemblyLoader.OpenAll(manifest);
        try
        {
            opened.Sort((x, y) =>
            {
                int c = string.CompareOrdinal(x.SortKey, y.SortKey);
                return c != 0 ? c : string.CompareOrdinal(x.Input.RelativePath, y.Input.RelativePath);
            });

            var seenIdentities = new HashSet<string>(StringComparer.Ordinal);
            for (int i = 0; i < opened.Count; i++)
            {
                OpenedAssembly asm = opened[i];
                asm.Index = i;
                if (!seenIdentities.Add(asm.SortKey))
                {
                    throw new ExporterException(
                        $"duplicate assembly identity in manifest: {asm.IdentityKey} ({asm.Input.RelativePath})");
                }
            }

            string outFull = Path.GetFullPath(outDir);
            Directory.CreateDirectory(outFull);
            string recordsPath = Path.Combine(outFull, "records.jsonl");
            string manifestOutPath = Path.Combine(outFull, "manifest.json");
            string recordsTmp = recordsPath + ".tmp";
            string manifestTmp = manifestOutPath + ".tmp";

            // A failed export must never leave a manifest that looks like a complete result.
            if (File.Exists(manifestOutPath))
            {
                File.Delete(manifestOutPath);
            }

            var resolver = new EnumUnderlyingResolver(opened);
            var reports = new List<AssemblyReport>();
            try
            {
                using (var writer = new RecordWriter(recordsTmp))
                {
                    foreach (OpenedAssembly asm in opened)
                    {
                        var assemblyExporter = new AssemblyExporter(asm, opened, resolver, writer);
                        reports.Add(assemblyExporter.Run());
                    }
                }

                WriteManifest(manifestTmp, reports);
                File.Move(recordsTmp, recordsPath, overwrite: true);
                File.Move(manifestTmp, manifestOutPath, overwrite: true);
            }
            catch
            {
                TryDelete(recordsTmp);
                TryDelete(manifestTmp);
                TryDelete(manifestOutPath);
                throw;
            }

            return reports;
        }
        finally
        {
            foreach (OpenedAssembly asm in opened)
            {
                asm.Dispose();
            }
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
            // Best-effort cleanup of temporary/partial output; the original failure is rethrown.
        }
    }

    private static void WriteManifest(string path, List<AssemblyReport> reports)
    {
        using var fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16);
        using var w = new Utf8JsonWriter(fs, Json.IndentedOptions);
        w.WriteStartObject();
        w.WriteString("format", FormatName);
        w.WriteNumber("schemaVersion", SchemaVersion);
        w.WriteNumber("formatVersion", FormatVersion);
        w.WriteString("recordsFile", "records.jsonl");
        w.WritePropertyName("assemblies");
        w.WriteStartArray();
        foreach (AssemblyReport report in reports)
        {
            OpenedAssembly asm = report.Assembly;
            AssemblyIdentity id = asm.Identity;
            w.WriteStartObject();
            w.WriteNumber("index", asm.Index);
            w.WriteString("identityKey", asm.IdentityKey);
            w.WriteString("name", id.Name);
            w.WriteString("version", id.Version);
            w.WriteString("culture", id.Culture);
            w.WriteString("publicKeyToken", id.PublicKeyToken);
            w.WriteString("publicKeyHex", id.PublicKeyHex);
            w.WriteNumber("flags", id.Flags);
            w.WriteNumber("hashAlgorithm", id.HashAlgorithm);
            w.WriteString("path", asm.Input.RelativePath);
            w.WriteNumber("fileSize", asm.Input.DeclaredSize);
            w.WriteString("sha256", asm.Input.DeclaredSha256);
            w.WritePropertyName("module");
            w.WriteStartObject();
            w.WriteString("name", id.ModuleName);
            w.WriteNumber("generation", id.ModuleGeneration);
            w.WriteString("mvid", id.Mvid);
            w.WriteString("generationId", id.GenerationId);
            w.WriteString("baseGenerationId", id.BaseGenerationId);
            w.WriteEndObject();
            w.WriteNumber("recordCount", report.RecordCount);
            w.WritePropertyName("tables");
            w.WriteStartArray();
            foreach (TableReport table in report.Tables)
            {
                w.WriteStartObject();
                w.WriteString("name", table.Name);
                w.WriteNumber("table", table.Table);
                w.WriteNumber("rows", table.Rows);
                w.WriteNumber("emitted", table.Emitted);
                w.WriteString("ridSource", table.RidSource);
                w.WriteEndObject();
            }
            w.WriteEndArray();
            w.WriteEndObject();
        }
        w.WriteEndArray();

        w.WritePropertyName("totals");
        w.WriteStartObject();
        w.WriteNumber("records", reports.Sum(r => r.RecordCount));
        w.WritePropertyName("byTable");
        w.WriteStartArray();
        for (int t = 0; t <= LastCliTableIndex; t++)
        {
            long count = reports.Sum(r => r.Tables[t].Emitted);
            w.WriteStartObject();
            w.WriteString("name", TableNames[t]);
            w.WriteNumber("table", t);
            w.WriteNumber("records", count);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteEndObject();
        w.WriteEndObject();
        w.Flush();
        fs.WriteByte((byte)'\n');
        fs.Flush();
    }
}
