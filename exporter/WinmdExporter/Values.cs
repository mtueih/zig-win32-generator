// SPDX-License-Identifier: ISC
using System.Buffers.Binary;
using System.Collections.Immutable;
using System.Globalization;
using System.Reflection.Metadata;
using System.Text.Json;

namespace WinmdExporter;

internal static class ConstantTypeNames
{
    public static string Name(int code) => code switch
    {
        0 => "Invalid",
        2 => "Boolean",
        3 => "Char",
        4 => "SByte",
        5 => "Byte",
        6 => "Int16",
        7 => "UInt16",
        8 => "Int32",
        9 => "UInt32",
        10 => "Int64",
        11 => "UInt64",
        12 => "Single",
        13 => "Double",
        14 => "String",
        18 => "NullReference",
        _ => "Unknown",
    };

    public static string PrimitiveName(int code) =>
        IrTypes.PrimitiveNames.TryGetValue(code, out string? n) ? n : $"Unknown(0x{code:X2})";
}

/// <summary>Writes exact bit-pattern representations of primitive values.</summary>
internal static class PrimitiveValues
{
    public static void WriteBool(Utf8JsonWriter w, bool value, bool asPropertyValue = false)
    {
        if (!asPropertyValue)
        {
            w.WriteStartObject();
        }
        w.WriteString("kind", "boolean");
        w.WriteBoolean("value", value);
        if (!asPropertyValue)
        {
            w.WriteEndObject();
        }
    }

    public static void WriteChar(Utf8JsonWriter w, char value)
    {
        w.WriteStartObject();
        w.WriteString("kind", "char");
        w.WriteNumber("code", (int)value);
        Json.Prop(w, "value", value.ToString());
        w.WriteEndObject();
    }

    public static void WriteInteger(Utf8JsonWriter w, int typeCode, int width, ulong bits, bool signed, bool emitValue)
    {
        w.WriteStartObject();
        w.WriteString("kind", "int");
        w.WriteNumber("typeCode", typeCode);
        w.WriteBoolean("signed", signed);
        w.WriteNumber("width", width);
        w.WriteString("bits", bits.ToString("x" + (width / 4).ToString(CultureInfo.InvariantCulture), CultureInfo.InvariantCulture));
        if (emitValue && width <= 32)
        {
            w.WritePropertyName("value");
            if (signed)
            {
                long v = width switch
                {
                    8 => (sbyte)(byte)bits,
                    16 => (short)(ushort)bits,
                    32 => (int)(uint)bits,
                    _ => throw new ExporterException($"internal error: emitValue for signed width {width}"),
                };
                w.WriteNumberValue(v);
            }
            else
            {
                ulong v = width switch
                {
                    8 => (byte)bits,
                    16 => (ushort)bits,
                    32 => (uint)bits,
                    _ => throw new ExporterException($"internal error: emitValue for unsigned width {width}"),
                };
                w.WriteNumberValue(v);
            }
        }
        w.WriteEndObject();
    }

    public static void WriteFloat(Utf8JsonWriter w, int typeCode, int width, ulong bits)
    {
        w.WriteStartObject();
        w.WriteString("kind", "float");
        w.WriteNumber("typeCode", typeCode);
        w.WriteNumber("width", width);
        w.WriteString("bits", bits.ToString("x" + (width / 4).ToString(CultureInfo.InvariantCulture), CultureInfo.InvariantCulture));
        w.WriteEndObject();
    }

    public static void WriteString(Utf8JsonWriter w, string value)
    {
        w.WriteStartObject();
        w.WriteString("kind", "string");
        w.WritePropertyName("value");
        Json.WriteString(w, value);
        w.WriteEndObject();
    }

    public static void WriteNull(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("kind", "null");
        w.WriteEndObject();
    }

    /// <summary>Writes a boxed primitive value according to a signature primitive type code.</summary>
    public static void WriteBoxedPrimitive(Utf8JsonWriter w, int typeCode, object? value)
    {
        if (value is null)
        {
            if (typeCode == 14)
            {
                WriteNull(w);
                return;
            }
            throw new ExporterException($"unexpected null value for primitive type code 0x{typeCode:X2}");
        }

        switch (typeCode)
        {
            case 2: // Boolean
                if (value is not bool b)
                {
                    throw new ExporterException($"expected Boolean value, got {value.GetType().Name}");
                }
                WriteBool(w, b);
                return;
            case 3: // Char
                if (value is char c)
                {
                    WriteChar(w, c);
                    return;
                }
                if (value is ushort us)
                {
                    WriteChar(w, (char)us);
                    return;
                }
                throw new ExporterException($"expected Char value, got {value.GetType().Name}");
            case 4:
                RequireType<sbyte>(value, typeCode, out sbyte sb);
                WriteInteger(w, 4, 8, (byte)sb, signed: true, emitValue: true);
                return;
            case 5:
                RequireType<byte>(value, typeCode, out byte by);
                WriteInteger(w, 5, 8, by, signed: false, emitValue: true);
                return;
            case 6:
                RequireType<short>(value, typeCode, out short s16);
                WriteInteger(w, 6, 16, (ushort)s16, signed: true, emitValue: true);
                return;
            case 7:
                RequireType<ushort>(value, typeCode, out ushort u16);
                WriteInteger(w, 7, 16, u16, signed: false, emitValue: true);
                return;
            case 8:
                RequireType<int>(value, typeCode, out int i32);
                WriteInteger(w, 8, 32, (uint)i32, signed: true, emitValue: true);
                return;
            case 9:
                RequireType<uint>(value, typeCode, out uint u32);
                WriteInteger(w, 9, 32, u32, signed: false, emitValue: true);
                return;
            case 10:
                RequireType<long>(value, typeCode, out long i64);
                WriteInteger(w, 10, 64, (ulong)i64, signed: true, emitValue: false);
                return;
            case 11:
                RequireType<ulong>(value, typeCode, out ulong u64);
                WriteInteger(w, 11, 64, u64, signed: false, emitValue: false);
                return;
            case 12:
                if (value is float f)
                {
                    WriteFloat(w, 12, 32, BitConverter.SingleToUInt32Bits(f));
                    return;
                }
                throw new ExporterException($"expected Single value, got {value.GetType().Name}");
            case 13:
                if (value is double d)
                {
                    WriteFloat(w, 13, 64, BitConverter.DoubleToUInt64Bits(d));
                    return;
                }
                throw new ExporterException($"expected Double value, got {value.GetType().Name}");
            case 14:
                if (value is string s)
                {
                    WriteString(w, s);
                    return;
                }
                throw new ExporterException($"expected String value, got {value.GetType().Name}");
            default:
                throw new ExporterException($"unsupported custom attribute primitive value type code 0x{typeCode:X2}");
        }
    }

    private static void RequireType<T>(object value, int typeCode, out T typed)
    {
        if (value is T t)
        {
            typed = t;
            return;
        }
        throw new ExporterException($"expected {typeof(T).Name} value for type code 0x{typeCode:X2}, got {value.GetType().Name}");
    }
}

internal static class ConstantWriter
{
    public static void Write(Utf8JsonWriter w, MetadataReader reader, Constant constant)
    {
        int typeCode = (int)constant.TypeCode;
        string typeName = ConstantTypeNames.Name(typeCode);
        BlobReader br = reader.GetBlobReader(constant.Value);
        int blobOffset = constant.Value.IsNil ? 0 : System.Reflection.Metadata.Ecma335.MetadataTokens.GetHeapOffset(constant.Value);
        int blobLength = constant.Value.IsNil ? 0 : br.Length;

        w.WriteNumber("typeCode", typeCode);
        w.WriteString("typeName", typeName);
        w.WritePropertyName("value");

        try
        {
            switch (typeCode)
            {
                case 2: // Boolean
                    {
                        RequireLength(blobLength, 1, typeName);
                        byte raw = br.ReadByte();
                        if (raw != 0 && raw != 1)
                        {
                            throw new ExporterException($"invalid Boolean constant payload byte 0x{raw:X2}");
                        }
                        PrimitiveValues.WriteBool(w, raw == 1);
                        break;
                    }
                case 3: // Char
                    {
                        RequireLength(blobLength, 2, typeName);
                        byte[] bytes = br.ReadBytes(2);
                        char c = (char)BinaryPrimitives.ReadUInt16LittleEndian(bytes);
                        PrimitiveValues.WriteChar(w, c);
                        break;
                    }
                case 4: // SByte
                    {
                        RequireLength(blobLength, 1, typeName);
                        sbyte v = br.ReadSByte();
                        PrimitiveValues.WriteInteger(w, 4, 8, (byte)v, signed: true, emitValue: true);
                        break;
                    }
                case 5: // Byte
                    {
                        RequireLength(blobLength, 1, typeName);
                        PrimitiveValues.WriteInteger(w, 5, 8, br.ReadByte(), signed: false, emitValue: true);
                        break;
                    }
                case 6: // Int16
                    {
                        RequireLength(blobLength, 2, typeName);
                        short v = br.ReadInt16();
                        PrimitiveValues.WriteInteger(w, 6, 16, (ushort)v, signed: true, emitValue: true);
                        break;
                    }
                case 7: // UInt16
                    {
                        RequireLength(blobLength, 2, typeName);
                        PrimitiveValues.WriteInteger(w, 7, 16, br.ReadUInt16(), signed: false, emitValue: true);
                        break;
                    }
                case 8: // Int32
                    {
                        RequireLength(blobLength, 4, typeName);
                        int v = br.ReadInt32();
                        PrimitiveValues.WriteInteger(w, 8, 32, (uint)v, signed: true, emitValue: true);
                        break;
                    }
                case 9: // UInt32
                    {
                        RequireLength(blobLength, 4, typeName);
                        PrimitiveValues.WriteInteger(w, 9, 32, br.ReadUInt32(), signed: false, emitValue: true);
                        break;
                    }
                case 10: // Int64
                    {
                        RequireLength(blobLength, 8, typeName);
                        long v = br.ReadInt64();
                        PrimitiveValues.WriteInteger(w, 10, 64, (ulong)v, signed: true, emitValue: false);
                        break;
                    }
                case 11: // UInt64
                    {
                        RequireLength(blobLength, 8, typeName);
                        PrimitiveValues.WriteInteger(w, 11, 64, br.ReadUInt64(), signed: false, emitValue: false);
                        break;
                    }
                case 12: // Single
                    {
                        RequireLength(blobLength, 4, typeName);
                        byte[] bytes = br.ReadBytes(4);
                        uint bits = BinaryPrimitives.ReadUInt32LittleEndian(bytes);
                        PrimitiveValues.WriteFloat(w, 12, 32, bits);
                        break;
                    }
                case 13: // Double
                    {
                        RequireLength(blobLength, 8, typeName);
                        byte[] bytes = br.ReadBytes(8);
                        ulong bits = BinaryPrimitives.ReadUInt64LittleEndian(bytes);
                        PrimitiveValues.WriteFloat(w, 13, 64, bits);
                        break;
                    }
                case 14: // String
                    {
                        byte[] bytes = br.ReadBytes(blobLength);
                        if ((bytes.Length & 1) != 0)
                        {
                            throw new ExporterException($"String constant payload has odd byte length {bytes.Length}");
                        }
                        char[] chars = new char[bytes.Length / 2];
                        for (int i = 0; i < chars.Length; i++)
                        {
                            chars[i] = (char)BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(i * 2, 2));
                        }
                        PrimitiveValues.WriteString(w, new string(chars));
                        break;
                    }
                case 18: // NullReference
                    {
                        if (blobLength == 4)
                        {
                            byte[] bytes = br.ReadBytes(4);
                            foreach (byte b in bytes)
                            {
                                if (b != 0)
                                {
                                    throw new ExporterException("NullReference constant payload must be empty or four zero bytes");
                                }
                            }
                        }
                        else if (blobLength != 0)
                        {
                            throw new ExporterException($"NullReference constant payload has unexpected length {blobLength}");
                        }
                        PrimitiveValues.WriteNull(w);
                        break;
                    }
                default:
                    throw new ExporterException($"unsupported constant type code 0x{typeCode:X2} ({typeName}) at blobOffset 0x{blobOffset:X}");
            }
        }
        catch (ExporterException ex)
        {
            throw new ExporterException($"constant at blobOffset 0x{blobOffset:X} length {blobLength}: {ex.Message}", ex);
        }
    }

    private static void RequireLength(int actual, int expected, string typeName)
    {
        if (actual != expected)
        {
            throw new ExporterException($"{typeName} constant payload length {actual} does not match expected {expected}");
        }
    }
}

/// <summary>Serializes decoded custom attribute arguments into explicit tagged CAValue objects.</summary>
internal sealed class CustomAttributeValueWriter
{
    private readonly AttributeTypeProvider _provider;

    public CustomAttributeValueWriter(AttributeTypeProvider provider)
    {
        _provider = provider;
    }

    public void WriteValue(Utf8JsonWriter w, CustomAttributeValue<TypeNode> value)
    {
        w.WriteStartObject();
        w.WritePropertyName("fixedArguments");
        w.WriteStartArray();
        foreach (CustomAttributeTypedArgument<TypeNode> arg in value.FixedArguments)
        {
            WriteTypedArgument(w, arg, includeType: true);
        }
        w.WriteEndArray();

        w.WritePropertyName("namedArguments");
        w.WriteStartArray();
        foreach (CustomAttributeNamedArgument<TypeNode> arg in value.NamedArguments)
        {
            w.WriteStartObject();
            string kind = (int)arg.Kind switch
            {
                0x53 => "field",
                0x54 => "property",
                _ => throw new ExporterException($"unsupported named argument kind 0x{(int)arg.Kind:X2} for \"{arg.Name}\""),
            };
            w.WriteString("kind", kind);
            Json.Prop(w, "name", arg.Name ?? "");
            Ir.Type(w, "type", arg.Type);
            w.WritePropertyName("value");
            WriteCaValue(w, arg.Type, arg.Value);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteEndObject();
    }

    private void WriteTypedArgument(Utf8JsonWriter w, CustomAttributeTypedArgument<TypeNode> arg, bool includeType)
    {
        if (includeType)
        {
            w.WriteStartObject();
            Ir.Type(w, "type", arg.Type);
            w.WritePropertyName("value");
        }
        WriteCaValue(w, arg.Type, arg.Value);
        if (includeType)
        {
            w.WriteEndObject();
        }
    }

    private void WriteCaValue(Utf8JsonWriter w, TypeNode type, object? value)
    {
        if (value is null)
        {
            PrimitiveValues.WriteNull(w);
            return;
        }

        if (_provider.IsSystemType(type))
        {
            if (value is SerializedTypeNameNode sn)
            {
                w.WriteStartObject();
                w.WriteString("kind", "type");
                Json.Prop(w, "serializedName", sn.Name);
                w.WriteEndObject();
                return;
            }
            throw new ExporterException($"System.Type custom attribute argument: expected serialized type name, got {value.GetType().Name}");
        }

        if (value is SerializedTypeNameNode bareSerialized)
        {
            w.WriteStartObject();
            w.WriteString("kind", "type");
            Json.Prop(w, "serializedName", bareSerialized.Name);
            w.WriteEndObject();
            return;
        }

        switch (type)
        {
            case PrimitiveNode p:
                if (p.Code == 28)
                {
                    // Tagged object: SRM yields the nested typed argument as boxed value.
                    if (value is CustomAttributeTypedArgument<TypeNode> boxed)
                    {
                        w.WriteStartObject();
                        w.WriteString("kind", "boxed");
                        Ir.Type(w, "type", boxed.Type);
                        w.WritePropertyName("value");
                        WriteCaValue(w, boxed.Type, boxed.Value);
                        w.WriteEndObject();
                        return;
                    }
                    throw new ExporterException($"tagged object custom attribute argument: unexpected decoded value shape {value.GetType().Name}");
                }
                if (p.Code == 22 || p.Code == 24 || p.Code == 25 || p.Code == 1)
                {
                    throw new ExporterException($"custom attribute argument has unsupported primitive type {p.Name} (code 0x{p.Code:X2})");
                }
                PrimitiveValues.WriteBoxedPrimitive(w, p.Code, value);
                return;

            case NamedNode:
            case SerializedTypeNameNode:
                {
                    PrimitiveTypeCode underlying = _provider.GetUnderlyingEnumType(type);
                    int underCode = (int)underlying;
                    w.WriteStartObject();
                    w.WriteString("kind", "enum");
                    Ir.Type(w, "type", type);
                    w.WritePropertyName("underlyingType");
                    w.WriteStartObject();
                    w.WriteNumber("code", underCode);
                    w.WriteString("name", ConstantTypeNames.PrimitiveName(underCode));
                    w.WriteEndObject();
                    w.WritePropertyName("value");
                    PrimitiveValues.WriteBoxedPrimitive(w, underCode, value);
                    w.WriteEndObject();
                    return;
                }

            case WrapperNode { Kind: "szarray" } sz:
                {
                    if (value is not ImmutableArray<CustomAttributeTypedArgument<TypeNode>> items)
                    {
                        throw new ExporterException($"SZARRAY custom attribute argument: unexpected decoded value shape {value.GetType().Name}");
                    }
                    w.WriteStartObject();
                    w.WriteString("kind", "array");
                    Ir.Type(w, "elementType", sz.Element);
                    w.WritePropertyName("items");
                    w.WriteStartArray();
                    foreach (CustomAttributeTypedArgument<TypeNode> item in items)
                    {
                        WriteCaValue(w, item.Type, item.Value);
                    }
                    w.WriteEndArray();
                    w.WriteEndObject();
                    return;
                }

            default:
                throw new ExporterException($"unsupported custom attribute argument type {EnumUnderlyingResolver.DescribeType(type)}");
        }
    }
}
