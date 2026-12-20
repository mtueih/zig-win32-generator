// SPDX-License-Identifier: ISC
using System.Text.Json;

namespace WinmdExporter;

/// <summary>
/// Containment rules for manifest "path" values. A path is relative to the manifest directory and
/// must stay inside it: no "..", no drive/ADS colon, no UNC or extended-length prefix, no segment
/// ending in '.' or ' ' (Windows normalizes those away) and no reserved DOS device name.
/// </summary>
internal static class ManifestPathValidator
{
    private static readonly string[] ReservedDeviceNames =
    {
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };

    /// <summary>
    /// Returns a specific reason why <paramref name="relativePath"/> cannot be a manifest path, or
    /// <c>null</c> when it is an acceptable relative path.
    /// </summary>
    public static string? RejectReason(string relativePath)
    {
        if (relativePath.Length == 0)
        {
            return "must not be empty";
        }
        if (Path.IsPathRooted(relativePath))
        {
            return "must be relative to the manifest directory";
        }
        if (relativePath.StartsWith(@"\\", StringComparison.Ordinal) ||
            relativePath.StartsWith("//", StringComparison.Ordinal))
        {
            return "must not be a UNC or extended-length path";
        }
        if (relativePath.Contains(':'))
        {
            return "must not contain ':' (drive letter or alternate data stream)";
        }
        foreach (string raw in relativePath.Split(new[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries))
        {
            if (string.Equals(raw, "..", StringComparison.Ordinal))
            {
                return "must not escape the manifest directory with \"..\"";
            }
            if (raw[raw.Length - 1] is '.' or ' ')
            {
                return "must not end a path segment with '.' or ' ' (Windows normalizes those away)";
            }
            string stem = raw.Split('.')[0];
            foreach (string reserved in ReservedDeviceNames)
            {
                if (string.Equals(stem, reserved, StringComparison.OrdinalIgnoreCase))
                {
                    return $"must not use the reserved DOS device name \"{reserved}\"";
                }
            }
        }
        return null;
    }

    /// <summary>
    /// True when <paramref name="fullPath"/> lies inside <paramref name="baseDirectory"/> (the
    /// directory itself does not count). Comparison is case-insensitive because this tool targets
    /// Windows.
    /// </summary>
    public static bool IsInsideBaseDirectory(string fullPath, string baseDirectory)
    {
        string prefix = baseDirectory.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        return fullPath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    }
}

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
                string? reject = ManifestPathValidator.RejectReason(relPath);
                if (reject is not null)
                {
                    throw new ExporterException($"{where}: \"path\" {reject}, got \"{relPath}\"");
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
                if (!ManifestPathValidator.IsInsideBaseDirectory(resolved, baseDir))
                {
                    throw new ExporterException(
                        $"{where}: \"path\" must stay inside the manifest directory, got \"{relPath}\" (resolves outside \"{baseDir}\")");
                }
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
