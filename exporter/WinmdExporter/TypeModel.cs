// SPDX-License-Identifier: ISC
using System.Collections.Immutable;
using System.Reflection.Metadata;

namespace WinmdExporter;

/// <summary>Lossless tagged union for decoded signature types. Named types keep raw type kind as encoded.</summary>
internal abstract record TypeNode;

internal sealed record PrimitiveNode(int Code, string Name) : TypeNode;

internal sealed record NamedNode(string Kind, EntityHandle Handle, int RawTypeKind) : TypeNode;

internal sealed record ModifiedNode(bool Required, TypeNode Modifier, TypeNode Unmodified) : TypeNode;

/// <summary>One-child wrapper: pointer, byref, szarray, pinned.</summary>
internal sealed record WrapperNode(string Kind, TypeNode Element) : TypeNode;

internal sealed record ArrayNode(TypeNode Element, int Rank, int[] Sizes, int[] LowerBounds) : TypeNode;

internal sealed record GenericInstNode(TypeNode Generic, TypeNode[] Arguments) : TypeNode;

internal sealed record GenericParamNode(bool IsMethod, int Index) : TypeNode;

internal sealed record FunctionPointerNode(MethodSignatureNode Signature) : TypeNode;

/// <summary>Result of ICustomAttributeTypeProvider.GetTypeFromSerializedName; only appears as a CA value.</summary>
internal sealed record SerializedTypeNameNode(string Name) : TypeNode;

internal sealed record SystemTypeNode : TypeNode;

internal sealed record MethodSignatureNode(
    int Header,
    int CallingConvention,
    int Attributes,
    bool Generic,
    bool Instance,
    bool ExplicitThis,
    int GenericParameterCount,
    int RequiredParameterCount,
    TypeNode ReturnType,
    TypeNode[] ParameterTypes)
{
    public static MethodSignatureNode From(MethodSignature<TypeNode> sig)
    {
        SignatureHeader h = sig.Header;
        return new MethodSignatureNode(
            (int)h.RawValue,
            (int)h.CallingConvention,
            (int)h.Attributes,
            h.IsGeneric,
            h.IsInstance,
            h.HasExplicitThis,
            sig.GenericParameterCount,
            sig.RequiredParameterCount,
            sig.ReturnType,
            sig.ParameterTypes.ToArray());
    }
}

internal static class IrTypes
{
    public static readonly IReadOnlyDictionary<int, string> PrimitiveNames = new Dictionary<int, string>
    {
        [1] = "Void",
        [2] = "Boolean",
        [3] = "Char",
        [4] = "SByte",
        [5] = "Byte",
        [6] = "Int16",
        [7] = "UInt16",
        [8] = "Int32",
        [9] = "UInt32",
        [10] = "Int64",
        [11] = "UInt64",
        [12] = "Single",
        [13] = "Double",
        [14] = "String",
        [22] = "TypedReference",
        [24] = "IntPtr",
        [25] = "UIntPtr",
        [28] = "Object",
    };

    public static PrimitiveNode Primitive(PrimitiveTypeCode code)
    {
        int value = (int)code;
        if (!PrimitiveNames.TryGetValue(value, out string? name))
        {
            throw new ExporterException($"unsupported primitive type code 0x{value:X2}");
        }
        return new PrimitiveNode(value, name);
    }

    public static MethodSignatureNode Signature(MethodSignature<TypeNode> sig) => MethodSignatureNode.From(sig);
}
