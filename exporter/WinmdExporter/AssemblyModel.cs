// SPDX-License-Identifier: ISC
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;

namespace WinmdExporter;

internal sealed record AssemblyIdentity(
    bool IsAssembly,
    string Name,
    string Version,
    string Culture,
    string PublicKeyToken,
    string PublicKeyHex,
    int Flags,
    int HashAlgorithm,
    string ModuleName,
    int ModuleGeneration,
    string Mvid,
    string GenerationId,
    string BaseGenerationId);

internal sealed class OpenedAssembly : IDisposable
{
    public required int Index { get; set; }
    public required InputAssembly Input { get; init; }
    public required FileStream Stream { get; init; }
    public required PEReader Pe { get; init; }
    public required MetadataReader Reader { get; init; }
    public required AssemblyIdentity Identity { get; init; }
    public required string IdentityKey { get; init; }
    public required string SortKey { get; init; }
    public required string Label { get; init; }
    public byte[]? RawFileHash { get; init; }

    public void Dispose()
    {
        Pe.Dispose();
        Stream.Dispose();
    }
}

internal static class AssemblyLoader
{
    public static List<OpenedAssembly> OpenAll(InputManifest manifest)
    {
        var opened = new List<OpenedAssembly>();
        try
        {
            foreach (InputAssembly input in manifest.Assemblies)
            {
                opened.Add(OpenOne(input));
            }
            return opened;
        }
        catch
        {
            foreach (OpenedAssembly a in opened)
            {
                a.Dispose();
            }
            throw;
        }
    }

    private static OpenedAssembly OpenOne(InputAssembly input)
    {
        if (!File.Exists(input.ResolvedPath))
        {
            throw new ExporterException($"input assembly not found: {input.RelativePath}");
        }

        FileStream? fs = null;
        PEReader? pe = null;
        try
        {
            fs = new FileStream(input.ResolvedPath, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16, FileOptions.SequentialScan);
            long actualSize = fs.Length;
            if (actualSize != input.DeclaredSize)
            {
                throw new ExporterException(
                    $"input {input.RelativePath}: size mismatch: manifest declares {input.DeclaredSize}, file is {actualSize} bytes");
            }
            byte[] hash = SHA256.HashData(fs);
            string actualSha = Convert.ToHexString(hash).ToLowerInvariant();
            if (!string.Equals(actualSha, input.DeclaredSha256, StringComparison.Ordinal))
            {
                throw new ExporterException(
                    $"input {input.RelativePath}: sha256 mismatch: manifest declares {input.DeclaredSha256}, file is {actualSha}");
            }
            fs.Position = 0;

            pe = new PEReader(fs, PEStreamOptions.PrefetchMetadata);
            MetadataReader reader = pe.GetMetadataReader(MetadataReaderOptions.None);

            AssemblyIdentity identity = ReadIdentity(reader, input.RelativePath);
            string identityKey = identity.IsAssembly
                ? $"{identity.Name}|{identity.Version}|{(identity.Culture.Length == 0 ? "neutral" : identity.Culture)}|{identity.PublicKeyToken}"
                : $"module|{identity.ModuleName}";
            string sortKey = identity.IsAssembly
                ? identity.Name + "\u0001" + identity.Version + "\u0001" + identity.Culture + "\u0001" + identity.PublicKeyToken
                : Path.GetFileName(input.RelativePath.Replace('\\', '/'));

            return new OpenedAssembly
            {
                Index = -1,
                Input = input,
                Stream = fs,
                Pe = pe,
                Reader = reader,
                Identity = identity,
                IdentityKey = identityKey,
                SortKey = sortKey,
                Label = $"{identityKey} [{input.RelativePath}]",
                RawFileHash = hash,
            };
        }
        catch (ExporterException)
        {
            pe?.Dispose();
            fs?.Dispose();
            throw;
        }
        catch (Exception ex) when (ex is BadImageFormatException or InvalidOperationException or IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException)
        {
            pe?.Dispose();
            fs?.Dispose();
            throw new ExporterException($"input {input.RelativePath}: invalid or unreadable winmd/PE metadata: {ex.Message}", ex);
        }
    }

    private static AssemblyIdentity ReadIdentity(MetadataReader reader, string relativePath)
    {
        ModuleDefinition module = reader.GetModuleDefinition();
        string moduleName = Str(reader, module.Name);
        string mvid = GuidString(reader, module.Mvid);
        string generationId = GuidString(reader, module.GenerationId);
        string baseGenerationId = GuidString(reader, module.BaseGenerationId);

        if (!reader.IsAssembly)
        {
            return new AssemblyIdentity(
                false, "", "0.0.0.0", "", "", "", 0, 0,
                moduleName, module.Generation, mvid, generationId, baseGenerationId);
        }

        AssemblyDefinition asm = reader.GetAssemblyDefinition();
        string name = Str(reader, asm.Name);
        string version = FormatVersion(asm.Version);
        string culture = Str(reader, asm.Culture);
        byte[] publicKey = BlobBytes(reader, asm.PublicKey);
        string publicKeyHex = Hex(publicKey);
        string token = ComputePublicKeyToken(publicKey);
        return new AssemblyIdentity(
            true, name, version, culture, token, publicKeyHex,
            (int)asm.Flags, (int)asm.HashAlgorithm,
            moduleName, module.Generation, mvid, generationId, baseGenerationId);
    }

    public static string Str(MetadataReader reader, StringHandle handle) =>
        handle.IsNil ? "" : reader.GetString(handle);

    /// <summary>Version formatting is the single rule in <see cref="AssemblyIdentityMatcher.NormalizeVersion"/>.</summary>
    public static string FormatVersion(Version? version) => AssemblyIdentityMatcher.NormalizeVersion(version);

    public static string GuidString(MetadataReader reader, GuidHandle handle) =>
        handle.IsNil ? "" : reader.GetGuid(handle).ToString("D").ToLowerInvariant();

    public static byte[] BlobBytes(MetadataReader reader, BlobHandle handle) =>
        handle.IsNil ? Array.Empty<byte>() : reader.GetBlobBytes(handle);

    public static string Hex(byte[] bytes) => Convert.ToHexString(bytes).ToLowerInvariant();

    public static string ComputePublicKeyToken(byte[] publicKey)
    {
        if (publicKey.Length == 0)
        {
            return "";
        }
        byte[] hash = SHA1.HashData(publicKey);
        var token = new byte[8];
        for (int i = 0; i < 8; i++)
        {
            token[i] = hash[hash.Length - 1 - i];
        }
        return Hex(token);
    }
}
