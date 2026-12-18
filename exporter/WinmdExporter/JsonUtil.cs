// SPDX-License-Identifier: ISC
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace WinmdExporter;

/// <summary>Deterministic JSON primitives shared by the manifest and record writers.</summary>
internal static class Json
{
    public static readonly JsonWriterOptions CompactOptions = new()
    {
        Indented = false,
        SkipValidation = false,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static readonly JsonWriterOptions IndentedOptions = new()
    {
        Indented = true,
        IndentCharacter = ' ',
        IndentSize = 2,
        NewLine = "\n",
        SkipValidation = false,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static void Prop(Utf8JsonWriter w, string name, string value)
    {
        w.WritePropertyName(name);
        WriteString(w, value);
    }

    public static void WriteString(Utf8JsonWriter w, string value)
    {
        if (HasLoneSurrogate(value))
        {
            // Utf8JsonWriter cannot encode unpaired UTF-16 code units. Escape them by hand so
            // unusual metadata strings / char constants still round-trip exactly.
            w.WriteRawValue(EscapeLoneSurrogates(value), skipInputValidation: true);
        }
        else
        {
            w.WriteStringValue(value);
        }
    }

    public static void NullableString(Utf8JsonWriter w, string name, string? value)
    {
        if (value is null)
        {
            w.WriteNull(name);
        }
        else
        {
            Prop(w, name, value);
        }
    }

    private static bool HasLoneSurrogate(string s)
    {
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 >= s.Length || !char.IsLowSurrogate(s[i + 1]))
                {
                    return true;
                }
                i++;
            }
            else if (char.IsLowSurrogate(c))
            {
                return true;
            }
        }
        return false;
    }

    private static string EscapeLoneSurrogates(string s)
    {
        var sb = new StringBuilder(s.Length + 16);
        sb.Append('"');
        foreach (char c in s)
        {
            switch (c)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\b': sb.Append("\\b"); break;
                case '\f': sb.Append("\\f"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (c < 0x20 || char.IsSurrogate(c))
                    {
                        sb.Append("\\u");
                        sb.Append(((int)c).ToString("x4", System.Globalization.CultureInfo.InvariantCulture));
                    }
                    else
                    {
                        sb.Append(c);
                    }
                    break;
            }
        }
        sb.Append('"');
        return sb.ToString();
    }
}

/// <summary>Writers for IR value shapes (handles, type nodes, method signatures).</summary>
internal static class Ir
{
    public static void HandleValue(Utf8JsonWriter w, EntityHandle handle)
    {
        if (handle.IsNil)
        {
            w.WriteNullValue();
            return;
        }
        w.WriteStartObject();
        w.WriteNumber("table", (int)handle.Kind);
        w.WriteNumber("rid", MetadataTokens.GetRowNumber(handle));
        w.WriteEndObject();
    }

    public static void Handle(Utf8JsonWriter w, string name, EntityHandle handle)
    {
        w.WritePropertyName(name);
        HandleValue(w, handle);
    }

    public static void Handles(Utf8JsonWriter w, string name, IEnumerable<EntityHandle> handles)
    {
        w.WritePropertyName(name);
        w.WriteStartArray();
        foreach (EntityHandle h in handles)
        {
            HandleValue(w, h);
        }
        w.WriteEndArray();
    }

    public static void Type(Utf8JsonWriter w, string name, TypeNode node)
    {
        w.WritePropertyName(name);
        TypeValue(w, node);
    }

    public static void TypeValue(Utf8JsonWriter w, TypeNode node)
    {
        w.WriteStartObject();
        switch (node)
        {
            case PrimitiveNode p:
                w.WriteString("kind", "primitive");
                w.WriteNumber("code", p.Code);
                w.WriteString("name", p.Name);
                break;
            case NamedNode n:
                w.WriteString("kind", n.Kind);
                Handle(w, "handle", n.Handle);
                w.WriteNumber("rawTypeKind", n.RawTypeKind);
                break;
            case ModifiedNode m:
                w.WriteString("kind", "modified");
                w.WriteBoolean("required", m.Required);
                w.WritePropertyName("modifier");
                TypeValue(w, m.Modifier);
                w.WritePropertyName("unmodified");
                TypeValue(w, m.Unmodified);
                break;
            case WrapperNode wnode:
                w.WriteString("kind", wnode.Kind);
                w.WritePropertyName("element");
                TypeValue(w, wnode.Element);
                break;
            case ArrayNode a:
                w.WriteString("kind", "array");
                w.WritePropertyName("element");
                TypeValue(w, a.Element);
                w.WriteNumber("rank", a.Rank);
                w.WritePropertyName("sizes");
                w.WriteStartArray();
                foreach (int size in a.Sizes)
                {
                    w.WriteNumberValue(size);
                }
                w.WriteEndArray();
                w.WritePropertyName("lowerBounds");
                w.WriteStartArray();
                foreach (int lb in a.LowerBounds)
                {
                    w.WriteNumberValue(lb);
                }
                w.WriteEndArray();
                break;
            case GenericInstNode g:
                w.WriteString("kind", "genericInst");
                w.WritePropertyName("generic");
                TypeValue(w, g.Generic);
                w.WritePropertyName("arguments");
                w.WriteStartArray();
                foreach (TypeNode arg in g.Arguments)
                {
                    TypeValue(w, arg);
                }
                w.WriteEndArray();
                break;
            case GenericParamNode gp:
                w.WriteString("kind", gp.IsMethod ? "genericMethodParam" : "genericTypeParam");
                w.WriteNumber("index", gp.Index);
                break;
            case FunctionPointerNode fp:
                w.WriteString("kind", "functionPointer");
                w.WritePropertyName("signature");
                MethodSignatureValue(w, fp.Signature);
                break;
            case SerializedTypeNameNode sn:
                w.WriteString("kind", "serializedType");
                Json.Prop(w, "name", sn.Name);
                break;
            case SystemTypeNode:
                w.WriteString("kind", "systemType");
                break;
            default:
                throw new ExporterException($"internal error: unhandled IR type node {node.GetType().Name}");
        }
        w.WriteEndObject();
    }

    public static void MethodSignature(Utf8JsonWriter w, string name, MethodSignatureNode sig)
    {
        w.WritePropertyName(name);
        MethodSignatureValue(w, sig);
    }

    public static void MethodSignatureValue(Utf8JsonWriter w, MethodSignatureNode sig)
    {
        w.WriteStartObject();
        w.WriteNumber("header", sig.Header);
        w.WriteNumber("callingConvention", sig.CallingConvention);
        w.WriteString("callingConventionName", CallingConventionName(sig.CallingConvention));
        w.WriteNumber("attributes", sig.Attributes);
        w.WriteBoolean("generic", sig.Generic);
        w.WriteBoolean("instance", sig.Instance);
        w.WriteBoolean("explicitThis", sig.ExplicitThis);
        w.WriteNumber("genericParameterCount", sig.GenericParameterCount);
        w.WriteNumber("requiredParameterCount", sig.RequiredParameterCount);
        w.WritePropertyName("returnType");
        TypeValue(w, sig.ReturnType);
        w.WritePropertyName("parameterTypes");
        w.WriteStartArray();
        foreach (TypeNode p in sig.ParameterTypes)
        {
            TypeValue(w, p);
        }
        w.WriteEndArray();
        w.WriteEndObject();
    }

    public static string CallingConventionName(int value) => value switch
    {
        0 => "Default",
        1 => "C",
        2 => "StdCall",
        3 => "ThisCall",
        4 => "FastCall",
        5 => "VarArgs",
        8 => "Property",
        9 => "Unmanaged",
        _ => "Unknown",
    };
}
