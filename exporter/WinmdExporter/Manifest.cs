// SPDX-License-Identifier: ISC
using System.Text.Json;

namespace WinmdExporter;

internal sealed class InputAssembly
{
    public required string ManifestPath { get; init; }
    public required string RelativePath { get; init; }
    public required string ResolvedPath { get; init; }
    public required long DeclaredSize { get; init; }
    public required string DeclaredSha256 { get; init; }
}

internal sealed class InputManifest
{
    public required string ManifestPath { get; init; }
    public required string BaseDirectory { get; init; }
    public required List<InputAssembly> Assemblies { get; init; }

    public static InputManifest Load(string manifestPath)
    {
        string full = Path.GetFullPath(manifestPath);
        if (!File.Exists(full))
        {
            throw new ExporterException($"manifest not found: {manifestPath}");
        }

        byte[] bytes;
        try
        {
            bytes = File.ReadAllBytes(full);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            throw new ExporterException($"cannot read manifest {manifestPath}: {ex.Message}", ex);
        }

        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(bytes, new JsonDocumentOptions
            {
                AllowTrailingCommas = false,
                CommentHandling = JsonCommentHandling.Disallow,
                MaxDepth = 32,
            });
        }
        catch (JsonException ex)
        {
            throw new ExporterException($"manifest {manifestPath} is not valid JSON: {ex.Message}", ex);
        }

        using (doc)
        {
            JsonElement root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new ExporterException($"manifest {manifestPath}: root must be an object");
            }
            if (!root.TryGetProperty("assemblies", out JsonElement assembliesElement) ||
                assembliesElement.ValueKind != JsonValueKind.Array)
            {
                throw new ExporterException($"manifest {manifestPath}: missing required array property \"assemblies\"");
            }

            string baseDir = Path.GetDirectoryName(full) ?? "";
            var result = new List<InputAssembly>();
            int index = 0;
            foreach (JsonElement entry in assembliesElement.EnumerateArray())
            {
                string where = $"manifest {manifestPath}: assemblies[{index}]";
                if (entry.ValueKind != JsonValueKind.Object)
                {
                    throw new ExporterException($"{where}: must be an object");
                }
                string relPath = RequireString(entry, "path", where);
                if (relPath.Length == 0)
                {
                    throw new ExporterException($"{where}: \"path\" must not be empty");
                }
                if (Path.IsPathRooted(relPath))
                {
                    throw new ExporterException($"{where}: \"path\" must be relative to the manifest directory, got \"{relPath}\"");
                }
                long size = RequireInt64(entry, "size", where);
                if (size < 0)
                {
                    throw new ExporterException($"{where}: \"size\" must be non-negative");
                }
                string sha = RequireString(entry, "sha256", where);
                string shaNorm = sha.ToLowerInvariant();
                if (shaNorm.Length != 64 || !IsLowerHex(shaNorm))
                {
                    throw new ExporterException($"{where}: \"sha256\" must be 64 lowercase/uppercase hexadecimal characters");
                }

                string resolved = Path.GetFullPath(Path.Combine(baseDir, relPath));
                result.Add(new InputAssembly
                {
                    ManifestPath = manifestPath,
                    RelativePath = relPath.Replace('\\', '/'),
                    ResolvedPath = resolved,
                    DeclaredSize = size,
                    DeclaredSha256 = shaNorm,
                });
                index++;
            }

            if (result.Count == 0)
            {
                throw new ExporterException($"manifest {manifestPath}: \"assemblies\" must not be empty");
            }

            return new InputManifest
            {
                ManifestPath = manifestPath,
                BaseDirectory = baseDir,
                Assemblies = result,
            };
        }
    }

    private static string RequireString(JsonElement obj, string name, string where)
    {
        if (!obj.TryGetProperty(name, out JsonElement el) || el.ValueKind != JsonValueKind.String)
        {
            throw new ExporterException($"{where}: missing required string property \"{name}\"");
        }
        return el.GetString() ?? "";
    }

    private static long RequireInt64(JsonElement obj, string name, string where)
    {
        if (!obj.TryGetProperty(name, out JsonElement el) || el.ValueKind != JsonValueKind.Number || !el.TryGetInt64(out long value))
        {
            throw new ExporterException($"{where}: missing required integer property \"{name}\"");
        }
        return value;
    }

    private static bool IsLowerHex(string s)
    {
        foreach (char c in s)
        {
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
            {
                return false;
            }
        }
        return true;
    }
}
