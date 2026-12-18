// SPDX-License-Identifier: ISC
using System.Collections.Immutable;
using System.Reflection.Metadata;

namespace WinmdExporter;

/// <summary>
/// Full signature type provider. Every construct is mapped to an explicit tagged node; an
/// unexpected construct throws instead of being dropped. TypeSpec references stay as handles so
/// recursive or cyclic metadata cannot recurse here.
/// </summary>
internal sealed class TypeSignatureProvider : ISignatureTypeProvider<TypeNode, object?>
{
    public TypeNode GetPrimitiveType(PrimitiveTypeCode typeCode) => IrTypes.Primitive(typeCode);

    public TypeNode GetTypeFromDefinition(MetadataReader reader, TypeDefinitionHandle handle, byte rawTypeKind) =>
        new NamedNode("typedef", handle, rawTypeKind);

    public TypeNode GetTypeFromReference(MetadataReader reader, TypeReferenceHandle handle, byte rawTypeKind) =>
        new NamedNode("typeref", handle, rawTypeKind);

    public TypeNode GetTypeFromSpecification(MetadataReader reader, object? genericContext, TypeSpecificationHandle handle, byte rawTypeKind) =>
        new NamedNode("typespec", handle, rawTypeKind);

    public TypeNode GetSZArrayType(TypeNode elementType) => new WrapperNode("szarray", elementType);

    public TypeNode GetArrayType(TypeNode elementType, ArrayShape shape) =>
        new ArrayNode(
            elementType,
            shape.Rank,
            shape.Sizes.IsDefault ? Array.Empty<int>() : shape.Sizes.ToArray(),
            shape.LowerBounds.IsDefault ? Array.Empty<int>() : shape.LowerBounds.ToArray());

    public TypeNode GetByReferenceType(TypeNode elementType) => new WrapperNode("byref", elementType);

    public TypeNode GetPointerType(TypeNode elementType) => new WrapperNode("pointer", elementType);

    public TypeNode GetGenericInstantiation(TypeNode genericType, ImmutableArray<TypeNode> typeArguments) =>
        new GenericInstNode(genericType, typeArguments.IsDefault ? Array.Empty<TypeNode>() : typeArguments.ToArray());

    public TypeNode GetGenericTypeParameter(object? genericContext, int index) => new GenericParamNode(false, index);

    public TypeNode GetGenericMethodParameter(object? genericContext, int index) => new GenericParamNode(true, index);

    public TypeNode GetFunctionPointerType(MethodSignature<TypeNode> signature) =>
        new FunctionPointerNode(MethodSignatureNode.From(signature));

    public TypeNode GetModifiedType(TypeNode modifier, TypeNode unmodifiedType, bool isRequired) =>
        new ModifiedNode(isRequired, modifier, unmodifiedType);

    public TypeNode GetPinnedType(TypeNode elementType) => new WrapperNode("pinned", elementType);
}
