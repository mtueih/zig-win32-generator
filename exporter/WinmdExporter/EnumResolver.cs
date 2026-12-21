// SPDX-License-Identifier: ISC
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Reflection;

namespace WinmdExporter;

/// <summary>
/// Decode-only resolver used solely to find the underlying primitive of enum types referenced by
/// custom attribute signatures (possibly through TypeRef/AssemblyRef into another input winmd).
/// It never rewrites or merges IR references; all emitted handles/scopes remain unresolved.
/// </summary>
internal sealed class EnumUnderlyingResolver
{
    private const int FlagPublicKey = 0x0001;

    private readonly IReadOnlyList<OpenedAssembly> _assemblies;
    private readonly TypeSignatureProvider _signatureProvider = new();
    private readonly Dictionary<(int Assembly, int Rid), PrimitiveTypeCode> _enumCache = new();
    private readonly Dictionary<int, Dictionary<string, TypeDefinitionHandle>> _topLevelCache = new();
    private readonly Dictionary<int, Dictionary<TypeDefinitionHandle, Dictionary<string, TypeDefinitionHandle>>> _nestedCache = new();
    private readonly Dictionary<(int Assembly, int Rid), (OpenedAssembly Assembly, TypeDefinitionHandle Type)> _typeRefCache = new();

    public EnumUnderlyingResolver(IReadOnlyList<OpenedAssembly> assemblies)
    {
        _assemblies = assemblies;
    }

    public PrimitiveTypeCode GetUnderlyingEnumType(OpenedAssembly current, TypeNode type)
    {
        if (type is SerializedTypeNameNode serialized)
        {
            return ResolveSerializedEnum(serialized.Name);
        }
        if (type is not NamedNode named)
        {
            throw new ExporterException($"enum underlying type: expected named type, got {DescribeType(type)}");
        }

        OpenedAssembly asm;
        TypeDefinitionHandle handle;
        switch (named.Kind)
        {
            case "typedef":
                asm = current;
                handle = (TypeDefinitionHandle)named.Handle;
                break;
            case "typeref":
                {
                    TypeReferenceHandle trh = (TypeReferenceHandle)named.Handle;
                    try
                    {
                        (asm, handle) = ResolveTypeReference(current, trh);
                    }
                    catch (ExporterException) when (TryGetExternalEnumUnderlying(current, trh, out PrimitiveTypeCode external))
                    {
                        return external;
                    }
                    break;
                }
            case "typespec":
                throw new ExporterException("enum underlying type: TypeSpec is not a valid enum type in a custom attribute signature");
            default:
                throw new ExporterException($"enum underlying type: unexpected type kind {named.Kind}");
        }

        var key = (asm.Index, MetadataTokens.GetRowNumber(handle));
        if (_enumCache.TryGetValue(key, out PrimitiveTypeCode cached))
        {
            return cached;
        }

        MetadataReader reader = asm.Reader;
        TypeDefinition td = reader.GetTypeDefinition(handle);
        string typeName = DescribeTypeDef(reader, handle);
        foreach (FieldDefinitionHandle fieldHandle in td.GetFields())
        {
            FieldDefinition field = reader.GetFieldDefinition(fieldHandle);
            if (AssemblyLoader.Str(reader, field.Name) != "value__")
            {
                continue;
            }
            if ((field.Attributes & FieldAttributes.Static) != 0)
            {
                continue;
            }
            TypeNode fieldType;
            try
            {
                fieldType = field.DecodeSignature(_signatureProvider, null);
            }
            catch (ExporterException ex)
            {
                throw new ExporterException($"enum {typeName} value__ field signature: {ex.Message}", ex);
            }
            if (fieldType is not PrimitiveNode primitive || !IsValidEnumUnderlying(primitive.Code))
            {
                throw new ExporterException($"enum {typeName} has unsupported value__ type {DescribeType(fieldType)}");
            }
            var result = (PrimitiveTypeCode)primitive.Code;
            _enumCache[key] = result;
            return result;
        }

        throw new ExporterException($"type {typeName} used as an enum in a custom attribute has no instance field named value__");
    }

    private static bool IsValidEnumUnderlying(int code) => code is >= 2 and <= 11;

    private readonly Dictionary<string, PrimitiveTypeCode> _serializedEnumCache = new(StringComparer.Ordinal);

    /// <summary>
    /// Named arguments carry a serialized reflection name. Assembly-qualified names must match
    /// an input identity exactly. Unqualified legacy names are accepted only for a unique input
    /// TypeDef; neither form may fall back to assemblies loaded by this process.
    /// </summary>
    private PrimitiveTypeCode ResolveSerializedEnum(string serializedName)
    {
        if (_serializedEnumCache.TryGetValue(serializedName, out PrimitiveTypeCode cached))
        {
            return cached;
        }
        SerializedIdentity identity = ParseSerializedIdentity(serializedName);

        var matches = new List<(OpenedAssembly Assembly, TypeDefinitionHandle Type)>();
        foreach (OpenedAssembly asm in _assemblies)
        {
            if (identity.AssemblyName is not null && !InputMatchesIdentity(asm, identity))
            {
                continue;
            }
            if (TryFindTypeDefByName(asm, identity.TypeName, out TypeDefinitionHandle found))
            {
                matches.Add((asm, found));
            }
        }
        if (matches.Count > 1)
        {
            throw new ExporterException($"enum type name \"{serializedName}\" is ambiguous across input assemblies");
        }
        if (matches.Count == 1)
        {
            (OpenedAssembly asm, TypeDefinitionHandle th) = matches[0];
            var key = (asm.Index, MetadataTokens.GetRowNumber(th));
            if (!_enumCache.TryGetValue(key, out PrimitiveTypeCode known))
            {
                known = ReadEnumUnderlying(asm, th);
                _enumCache[key] = known;
            }
            _serializedEnumCache[serializedName] = known;
            return known;
        }

        throw new ExporterException($"cannot resolve enum type name \"{serializedName}\": no exact input assembly/TypeDef identity matches");
    }

    private sealed record SerializedIdentity(string TypeName, string? AssemblyName, string? Version, string? Culture, string? PublicKeyToken);

    private static SerializedIdentity ParseSerializedIdentity(string value)
    {
        string[] parts = SplitReflectionName(value);
        if (parts.Length == 0 || parts[0].Length == 0)
        {
            throw new ExporterException($"malformed serialized enum type name \"{value}\"");
        }
        if (parts.Length == 1)
        {
            return new SerializedIdentity(parts[0], null, null, null, null);
        }
        // The first assembly component is its simple name; it is not a key=value pair.
        string name = parts[1];
        string? version = null, culture = null, token = null;
        for (int i = 2; i < parts.Length; i++)
        {
            int equals = parts[i].IndexOf('=');
            if (equals <= 0) throw new ExporterException($"malformed serialized enum assembly identity \"{value}\"");
            string key = parts[i][..equals].Trim();
            string partValue = parts[i][(equals + 1)..].Trim();
            switch (key.ToLowerInvariant())
            {
                case "version": version = partValue; break;
                case "culture": culture = partValue == "neutral" ? "" : partValue; break;
                case "publickeytoken": token = partValue == "null" ? "" : partValue.ToLowerInvariant(); break;
                default: throw new ExporterException($"unsupported serialized enum identity property \"{key}\" in \"{value}\"");
            }
        }
        return new SerializedIdentity(parts[0], name, version, culture, token);
    }

    private static string[] SplitReflectionName(string value)
    {
        var parts = new List<string>();
        int start = 0, brackets = 0;
        for (int i = 0; i < value.Length; i++)
        {
            if (value[i] == '[') brackets++;
            else if (value[i] == ']') brackets--;
            else if (value[i] == ',' && brackets == 0)
            {
                parts.Add(value[start..i].Trim());
                start = i + 1;
            }
            if (brackets < 0) throw new ExporterException($"malformed serialized enum type name \"{value}\"");
        }
        if (brackets != 0) throw new ExporterException($"malformed serialized enum type name \"{value}\"");
        parts.Add(value[start..].Trim());
        return parts.ToArray();
    }

    private static bool InputMatchesIdentity(OpenedAssembly asm, SerializedIdentity id)
    {
        // Every component of a serialized identity goes through the single documented rule set.
        if (!asm.Identity.IsAssembly || id.AssemblyName is null ||
            !AssemblyIdentityMatcher.NameMatches(asm.Identity.Name, id.AssemblyName))
        {
            return false;
        }
        return AssemblyIdentityMatcher.Matches(asm.Identity, id.AssemblyName, id.Version, id.Culture, id.PublicKeyToken);
    }

    private bool TryFindTypeDefByName(OpenedAssembly asm, string fullName, out TypeDefinitionHandle handle)
    {
        string[] nestedParts = fullName.Split('+');
        string first = nestedParts[0];
        int dot = first.LastIndexOf('.');
        string ns = dot >= 0 ? first.Substring(0, dot) : "";
        string name = dot >= 0 ? first.Substring(dot + 1) : first;
        if (!_topLevelCache.ContainsKey(asm.Index))
        {
            try
            {
                _ = FindTopLevel(asm, ns, name);
            }
            catch (ExporterException)
            {
                handle = default;
                return false;
            }
        }
        var map = _topLevelCache[asm.Index];
        if (!map.TryGetValue(ns + "\u0001" + name, out handle))
        {
            return false;
        }
        for (int i = 1; i < nestedParts.Length; i++)
        {
            try
            {
                handle = FindNested(asm, handle, nestedParts[i], "");
            }
            catch (ExporterException)
            {
                handle = default;
                return false;
            }
        }
        return true;
    }

    private static PrimitiveTypeCode ReadEnumUnderlying(OpenedAssembly asm, TypeDefinitionHandle handle)
    {
        MetadataReader reader = asm.Reader;
        TypeDefinition td = reader.GetTypeDefinition(handle);
        foreach (FieldDefinitionHandle fieldHandle in td.GetFields())
        {
            FieldDefinition field = reader.GetFieldDefinition(fieldHandle);
            if (AssemblyLoader.Str(reader, field.Name) != "value__" || (field.Attributes & FieldAttributes.Static) != 0)
            {
                continue;
            }
            TypeNode fieldType = field.DecodeSignature(new TypeSignatureProvider(), null);
            if (fieldType is PrimitiveNode p && IsValidEnumUnderlying(p.Code))
            {
                return (PrimitiveTypeCode)p.Code;
            }
            throw new ExporterException($"enum {DescribeTypeDef(reader, handle)} has unsupported value__ type {DescribeType(fieldType)}");
        }
        throw new ExporterException($"type {DescribeTypeDef(reader, handle)} used as an enum in a custom attribute has no instance field named value__");
    }

    /// <summary>
    /// Closed, audited BCL enum identities. No runtime assembly loading is permitted.
    /// </summary>
    private bool TryGetExternalEnumUnderlying(OpenedAssembly current, TypeReferenceHandle handle, out PrimitiveTypeCode underlying)
    {
        underlying = default;
        var names = new List<string>();
        if (!TryBuildTypeRefName(current, handle, names, new HashSet<(int, int)>()))
        {
            return false;
        }
        // Resolve only if the root scope is an AssemblyRef that is not among the input winmds.
        OpenedAssembly? owner = null;
        TypeReferenceHandle root = handle;
        while (true)
        {
            TypeReference tr = current.Reader.GetTypeReference(root);
            if (tr.ResolutionScope.Kind == HandleKind.TypeReference)
            {
                root = (TypeReferenceHandle)tr.ResolutionScope;
                continue;
            }
            if (tr.ResolutionScope.Kind == HandleKind.AssemblyReference)
            {
                AssemblyReference ar = current.Reader.GetAssemblyReference((AssemblyReferenceHandle)tr.ResolutionScope);
                string refName = AssemblyLoader.Str(current.Reader, ar.Name);
                string refVersion = AssemblyLoader.FormatVersion(ar.Version);
                string refCulture = AssemblyLoader.Str(current.Reader, ar.Culture);
                byte[] raw = AssemblyLoader.BlobBytes(current.Reader, ar.PublicKeyOrToken);
                bool hasPublicKey = ((int)ar.Flags & FlagPublicKey) != 0;
                string refToken = hasPublicKey ? AssemblyLoader.ComputePublicKeyToken(raw) : AssemblyLoader.Hex(raw);
                owner = FindAssembly(refName, refVersion, refCulture, refToken);
            }
            break;
        }
        if (owner is not null)
        {
            return false; // it belongs to an input winmd; resolution failure is a real error
        }

        string fullName = string.Join("+", names);
        TypeReference rootRef = current.Reader.GetTypeReference(root);
        AssemblyReference identityRef = current.Reader.GetAssemblyReference((AssemblyReferenceHandle)rootRef.ResolutionScope);
        string identityName = AssemblyLoader.Str(current.Reader, identityRef.Name);
        string identityVersion = AssemblyLoader.FormatVersion(identityRef.Version);
        string identityCulture = AssemblyLoader.Str(current.Reader, identityRef.Culture);
        byte[] identityRaw = AssemblyLoader.BlobBytes(current.Reader, identityRef.PublicKeyOrToken);
        string identityToken = ((int)identityRef.Flags & FlagPublicKey) != 0
            ? AssemblyLoader.ComputePublicKeyToken(identityRaw) : AssemblyLoader.Hex(identityRaw);
        foreach (ExternalEnum entry in ExternalEnums)
        {
            if (entry.TypeName == fullName && entry.MatchesIdentity(identityName, identityVersion, identityCulture, identityToken))
            {
                underlying = entry.Underlying;
                return true;
            }
        }
        throw new ExporterException($"external enum {fullName} from {identityName}|{identityVersion}|{identityCulture}|{identityToken} is not in the audited BCL enum whitelist");
    }

    private sealed record ExternalEnum(string TypeName, string AssemblyName, string Version, string Culture, string Token, PrimitiveTypeCode Underlying)
    {
        /// <summary>The whitelist entries are compared through the same rule set as every other identity.</summary>
        public bool MatchesIdentity(string name, string version, string culture, string token) =>
            AssemblyIdentityMatcher.NameMatches(AssemblyName, name) &&
            AssemblyIdentityMatcher.VersionMatchesText(version, Version) &&
            AssemblyIdentityMatcher.CultureMatches(culture, Culture) &&
            AssemblyIdentityMatcher.PublicKeyTokenMatches(token, Token);
    }
    private static readonly ExternalEnum[] ExternalEnums =
    {
        new("System.Runtime.InteropServices.CallingConvention", "netstandard", "2.1.0.0", "", "cc7b13ffcd2ddd51", PrimitiveTypeCode.Int32),
        new("System.Runtime.InteropServices.CharSet", "netstandard", "2.1.0.0", "", "cc7b13ffcd2ddd51", PrimitiveTypeCode.Int32),
        new("System.Runtime.InteropServices.LayoutKind", "netstandard", "2.1.0.0", "", "cc7b13ffcd2ddd51", PrimitiveTypeCode.Int32),
        new("System.Runtime.InteropServices.UnmanagedType", "netstandard", "2.1.0.0", "", "cc7b13ffcd2ddd51", PrimitiveTypeCode.Int32),
        new("System.AttributeTargets", "netstandard", "2.1.0.0", "", "cc7b13ffcd2ddd51", PrimitiveTypeCode.Int32),
    };

    /// <summary>
    /// Audited core-library assembly simple names that own the real System.Type contract type.
    /// A TypeRef named System.Type resolving through any other assembly is an ordinary type.
    /// </summary>
    private static readonly string[] CoreLibraryNames =
    {
        "mscorlib",
        "netstandard",
        "System.Runtime",
        "System.Private.CoreLib",
        "System.Private.Uri",
    };

    /// <summary>
    /// Public key tokens carried by those names in audited inputs. Comparison reuses
    /// <see cref="AssemblyIdentityMatcher.PublicKeyTokenMatches"/>; an unsigned reference passes.
    /// </summary>
    private static readonly string[] CoreLibraryTokens =
    {
        "cc7b13ffcd2ddd51", // netstandard contract family
        "b77a5c561934e089",    // mscorlib / System.Runtime ECMA key family
        "b03f5f7f11d50a3a",    // Microsoft key family (System.Runtime facades)
        "7cec85d7bea7798e",    // System.Private.CoreLib / System.Private.Uri family
    };

    /// <summary>True when the simple name is one of the audited core-library names.</summary>
    internal static bool IsCoreLibrarySimpleName(string? name)
    {
        foreach (string allowed in CoreLibraryNames)
        {
            if (AssemblyIdentityMatcher.NameMatches(allowed, name))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>True when the token is absent (unsigned) or one of the audited core-library tokens.</summary>
    internal static bool IsCoreLibraryToken(string? token)
    {
        string normalized = token ?? "";
        if (normalized.Length == 0)
        {
            return true;
        }
        foreach (string allowed in CoreLibraryTokens)
        {
            if (AssemblyIdentityMatcher.PublicKeyTokenMatches(normalized, allowed))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>
    /// True only when the AssemblyRef a TypeRef resolves through carries an audited core-library
    /// identity (name and public key token). Version and culture stay "any" because facade
    /// contracts carry them differently; every comparison reuses the shared matcher rule set.
    /// </summary>
    internal static bool IsCoreLibraryReference(MetadataReader reader, AssemblyReferenceHandle handle)
    {
        if (handle.IsNil)
        {
            return false;
        }
        AssemblyReference ar = reader.GetAssemblyReference(handle);
        if (!IsCoreLibrarySimpleName(AssemblyLoader.Str(reader, ar.Name)))
        {
            return false;
        }
        byte[] raw = AssemblyLoader.BlobBytes(reader, ar.PublicKeyOrToken);
        string token = ((int)ar.Flags & FlagPublicKey) != 0
            ? AssemblyLoader.ComputePublicKeyToken(raw)
            : AssemblyLoader.Hex(raw);
        return IsCoreLibraryToken(token);
    }

    private bool TryBuildTypeRefName(OpenedAssembly current, TypeReferenceHandle handle, List<string> names, HashSet<(int, int)> visited)
    {
        if (!visited.Add((current.Index, MetadataTokens.GetRowNumber(handle))))
        {
            return false;
        }
        TypeReference tr = current.Reader.GetTypeReference(handle);
        string name = AssemblyLoader.Str(current.Reader, tr.Name);
        string ns = AssemblyLoader.Str(current.Reader, tr.Namespace);
        if (tr.ResolutionScope.Kind == HandleKind.TypeReference)
        {
            if (!TryBuildTypeRefName(current, (TypeReferenceHandle)tr.ResolutionScope, names, visited))
            {
                return false;
            }
            names.Add(name);
            return true;
        }
        names.Add(ns.Length == 0 ? name : ns + "." + name);
        return true;
    }

    private (OpenedAssembly Assembly, TypeDefinitionHandle Type) ResolveTypeReference(OpenedAssembly current, TypeReferenceHandle handle)
    {
        var cacheKey = (current.Index, MetadataTokens.GetRowNumber(handle));
        if (_typeRefCache.TryGetValue(cacheKey, out var cached))
        {
            return cached;
        }

        var visiting = new HashSet<(int, int)>();
        var result = ResolveTypeReferenceCore(current, handle, visiting);
        _typeRefCache[cacheKey] = result;
        return result;
    }

    private (OpenedAssembly Assembly, TypeDefinitionHandle Type) ResolveTypeReferenceCore(
        OpenedAssembly current, TypeReferenceHandle handle, HashSet<(int, int)> visiting)
    {
        var visitKey = (current.Index, MetadataTokens.GetRowNumber(handle));
        if (!visiting.Add(visitKey))
        {
            throw new ExporterException($"cyclic TypeRef scope while resolving {DescribeTypeRef(current, handle)}");
        }

        MetadataReader reader = current.Reader;
        TypeReference tr = reader.GetTypeReference(handle);
        string ns = AssemblyLoader.Str(reader, tr.Namespace);
        string name = AssemblyLoader.Str(reader, tr.Name);
        EntityHandle scope = tr.ResolutionScope;

        if (scope.IsNil)
        {
            throw new ExporterException($"TypeRef {Format(ns, name)} has no resolution scope");
        }

        OpenedAssembly targetAssembly;
        TypeDefinitionHandle result;
        switch (scope.Kind)
        {
            case HandleKind.TypeReference:
                {
                    var outer = ResolveTypeReferenceCore(current, (TypeReferenceHandle)scope, visiting);
                    targetAssembly = outer.Assembly;
                    result = FindNested(targetAssembly, outer.Type, name, ns);
                    break;
                }
            case HandleKind.ModuleDefinition:
                {
                    targetAssembly = current;
                    result = FindTopLevel(current, ns, name);
                    break;
                }
            case HandleKind.AssemblyReference:
                {
                    AssemblyReference ar = reader.GetAssemblyReference((AssemblyReferenceHandle)scope);
                    string refName = AssemblyLoader.Str(reader, ar.Name);
                    string refVersion = AssemblyLoader.FormatVersion(ar.Version);
                    string refCulture = AssemblyLoader.Str(reader, ar.Culture);
                    byte[] raw = AssemblyLoader.BlobBytes(reader, ar.PublicKeyOrToken);
                    bool hasPublicKey = ((int)ar.Flags & FlagPublicKey) != 0;
                    string refToken = hasPublicKey ? AssemblyLoader.ComputePublicKeyToken(raw) : AssemblyLoader.Hex(raw);
                    targetAssembly = FindAssembly(refName, refVersion, refCulture, refToken)
                        ?? throw new ExporterException(
                            $"cannot resolve TypeRef {Format(ns, name)}: AssemblyRef {refName}|{refVersion}|{(refCulture.Length == 0 ? "neutral" : refCulture)}|{refToken} is not among the input assemblies");
                    result = FindTopLevel(targetAssembly, ns, name);
                    break;
                }
            case HandleKind.ModuleReference:
                throw new ExporterException($"cannot resolve TypeRef {Format(ns, name)}: resolution scope is ModuleRef (multi-module assembly unsupported for enum decoding)");
            default:
                throw new ExporterException($"cannot resolve TypeRef {Format(ns, name)}: unsupported resolution scope table {(int)scope.Kind}");
        }

        visiting.Remove(visitKey);
        return (targetAssembly, result);
    }

    private OpenedAssembly? FindAssembly(string name, string version, string culture, string token)
    {
        foreach (OpenedAssembly asm in _assemblies)
        {
            if (asm.Identity.IsAssembly &&
                AssemblyIdentityMatcher.Matches(asm.Identity, name, version, culture, token))
            {
                return asm;
            }
        }
        return null;
    }

    private TypeDefinitionHandle FindTopLevel(OpenedAssembly asm, string ns, string name)
    {
        if (!_topLevelCache.TryGetValue(asm.Index, out var map))
        {
            map = new Dictionary<string, TypeDefinitionHandle>(StringComparer.Ordinal);
            MetadataReader reader = asm.Reader;
            foreach (TypeDefinitionHandle th in reader.TypeDefinitions)
            {
                TypeDefinition td = reader.GetTypeDefinition(th);
                if (!td.GetDeclaringType().IsNil)
                {
                    continue;
                }
                string key = AssemblyLoader.Str(reader, td.Namespace) + "\u0001" + AssemblyLoader.Str(reader, td.Name);
                map.TryAdd(key, th);
            }
            _topLevelCache[asm.Index] = map;
        }
        if (map.TryGetValue(ns + "\u0001" + name, out TypeDefinitionHandle handle))
        {
            return handle;
        }
        throw new ExporterException($"cannot resolve TypeRef {Format(ns, name)} to a TypeDef in {asm.IdentityKey}");
    }

    private TypeDefinitionHandle FindNested(OpenedAssembly asm, TypeDefinitionHandle enclosing, string name, string ns)
    {
        if (!_nestedCache.TryGetValue(asm.Index, out var map))
        {
            map = new Dictionary<TypeDefinitionHandle, Dictionary<string, TypeDefinitionHandle>>();
            MetadataReader reader = asm.Reader;
            foreach (TypeDefinitionHandle th in reader.TypeDefinitions)
            {
                TypeDefinition td = reader.GetTypeDefinition(th);
                TypeDefinitionHandle decl = td.GetDeclaringType();
                if (decl.IsNil)
                {
                    continue;
                }
                if (!map.TryGetValue(decl, out var children))
                {
                    children = new Dictionary<string, TypeDefinitionHandle>(StringComparer.Ordinal);
                    map[decl] = children;
                }
                children.TryAdd(AssemblyLoader.Str(reader, td.Name), th);
            }
            _nestedCache[asm.Index] = map;
        }
        if (map.TryGetValue(enclosing, out var names) && names.TryGetValue(name, out TypeDefinitionHandle nested))
        {
            return nested;
        }
        throw new ExporterException($"cannot resolve nested TypeRef {Format(ns, name)} under {DescribeTypeDef(asm.Reader, enclosing)} in {asm.IdentityKey}");
    }

    private static string Format(string ns, string name) => ns.Length == 0 ? name : ns + "." + name;

    private static string DescribeTypeDef(MetadataReader reader, TypeDefinitionHandle handle)
    {
        TypeDefinition td = reader.GetTypeDefinition(handle);
        return Format(AssemblyLoader.Str(reader, td.Namespace), AssemblyLoader.Str(reader, td.Name));
    }

    private static string DescribeTypeRef(OpenedAssembly asm, TypeReferenceHandle handle)
    {
        TypeReference tr = asm.Reader.GetTypeReference(handle);
        return Format(AssemblyLoader.Str(asm.Reader, tr.Namespace), AssemblyLoader.Str(asm.Reader, tr.Name));
    }

    public static string DescribeType(TypeNode node) => node switch
    {
        PrimitiveNode p => $"primitive {p.Name}",
        NamedNode n => $"{n.Kind} {DescribeHandle(n.Handle)}",
        _ => node.GetType().Name,
    };

    private static string DescribeHandle(EntityHandle h) => h.IsNil ? "nil" : $"0x{MetadataTokens.GetToken(h):X8}";
}

/// <summary>Custom attribute type provider; every type/argument decision is resolved explicitly.</summary>
internal sealed class AttributeTypeProvider : ICustomAttributeTypeProvider<TypeNode>
{
    private readonly OpenedAssembly _current;
    private readonly EnumUnderlyingResolver _enums;

    public AttributeTypeProvider(OpenedAssembly current, EnumUnderlyingResolver enums)
    {
        _current = current;
        _enums = enums;
    }

    public TypeNode GetPrimitiveType(PrimitiveTypeCode typeCode) => IrTypes.Primitive(typeCode);

    public TypeNode GetTypeFromDefinition(MetadataReader reader, TypeDefinitionHandle handle, byte rawTypeKind) =>
        new NamedNode("typedef", handle, rawTypeKind);

    public TypeNode GetTypeFromReference(MetadataReader reader, TypeReferenceHandle handle, byte rawTypeKind)
    {
        TypeReference tr = reader.GetTypeReference(handle);
        if (AssemblyLoader.Str(reader, tr.Namespace) == "System" &&
            AssemblyLoader.Str(reader, tr.Name) == "Type" &&
            IsSystemTypeScope(reader, tr.ResolutionScope))
        {
            return new SystemTypeNode();
        }
        return new NamedNode("typeref", handle, rawTypeKind);
    }

    public TypeNode GetSZArrayType(TypeNode elementType) => new WrapperNode("szarray", elementType);

    public TypeNode GetSystemType() => new SystemTypeNode();

    /// <summary>
    /// The System.Type identity is an audited whitelist, not a namespace/name pair alone: the
    /// TypeRef's resolution scope must be the module itself or an AssemblyRef whose identity is
    /// one of the audited core libraries (mscorlib / netstandard / System.Runtime /
    /// System.Private.CoreLib / System.Private.Uri, compared through AssemblyIdentityMatcher).
    /// A same-named TypeRef resolving through any other assembly stays a plain NamedNode.
    /// </summary>
    private static bool IsSystemTypeScope(MetadataReader reader, EntityHandle resolutionScope)
    {
        if (resolutionScope.IsNil)
        {
            return false;
        }
        switch (resolutionScope.Kind)
        {
            case HandleKind.ModuleDefinition:
                return true;
            case HandleKind.AssemblyReference:
                return EnumUnderlyingResolver.IsCoreLibraryReference(reader, (AssemblyReferenceHandle)resolutionScope);
            default:
                return false;
        }
    }

    /// <summary>
    /// System.Type membership for already-decoded nodes uses the same audited identity: the
    /// namespace/name pair alone never decides, because win32metadata contains same-named
    /// TypeRefs that resolve to different AssemblyRefs.
    /// </summary>
    public bool IsSystemType(TypeNode type)
    {
        if (type is SystemTypeNode)
        {
            return true;
        }
        if (type is not NamedNode { Kind: "typedef" or "typeref" } named)
        {
            return false;
        }
        MetadataReader reader = _current.Reader;
        if (named.Kind == "typedef")
        {
            TypeDefinition td = reader.GetTypeDefinition((TypeDefinitionHandle)named.Handle);
            return AssemblyLoader.Str(reader, td.Namespace) == "System" &&
                AssemblyLoader.Str(reader, td.Name) == "Type";
        }
        TypeReference tr = reader.GetTypeReference((TypeReferenceHandle)named.Handle);
        if (AssemblyLoader.Str(reader, tr.Namespace) != "System" ||
            AssemblyLoader.Str(reader, tr.Name) != "Type")
        {
            return false;
        }
        return IsSystemTypeScope(reader, tr.ResolutionScope);
    }

    public TypeNode GetTypeFromSerializedName(string name) => new SerializedTypeNameNode(name);

    public PrimitiveTypeCode GetUnderlyingEnumType(TypeNode type) => _enums.GetUnderlyingEnumType(_current, type);
}
