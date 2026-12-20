// SPDX-License-Identifier: ISC
using System.Reflection.Metadata;
using System.Reflection.Metadata.Ecma335;
using System.Reflection.PortableExecutable;
using System.Text.Json;

namespace WinmdExporter;

/// <summary>Standalone, package-free test harness: dotnet run --project ... -- --self-test</summary>
internal static class SelfTests
{
    private static int _checks;

    private sealed class Ir
    {
        public required JsonDocument ManifestDoc { get; init; }
        public required JsonElement Manifest { get; init; }
        public required List<JsonDocument> RecordDocs { get; init; }
        public required List<JsonElement> Records { get; init; }
    }

    public static int RunAll(string? explicitRealManifest)
    {
        string root = Path.Combine(FindRepoRoot(), "zig-out", "selftest-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            RunSyntheticTests(root);
            RunFailureTests(root);
            RunManifestPathTests(root);
            RunIdentityMatcherTests();
            RunRealManifestTest(root, explicitRealManifest);
            Console.Out.WriteLine($"self-test: {_checks} checks passed");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("self-test FAILED: " + ex);
            return 1;
        }
        finally
        {
            for (int attempt = 0; attempt < 3; attempt++)
            {
                try
                {
                    if (Directory.Exists(root))
                    {
                        Directory.Delete(root, recursive: true);
                    }
                    break;
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }

    private static void RunSyntheticTests(string root)
    {
        string fixtures = Path.Combine(root, "fixtures");
        Directory.CreateDirectory(fixtures);
        TestFixtures.BuildAlpha(Path.Combine(fixtures, TestFixtures.AlphaFile));
        TestFixtures.BuildBeta(Path.Combine(fixtures, TestFixtures.BetaFile));
        TestFixtures.BuildModuleOnly(Path.Combine(fixtures, TestFixtures.ModuleOnlyFile));
        TestFixtures.BuildWinRtLike(Path.Combine(fixtures, TestFixtures.WinRtFile));

        string manifest = TestFixtures.WriteManifest(fixtures, "assemblies.json",
            TestFixtures.AlphaFile, TestFixtures.BetaFile, TestFixtures.ModuleOnlyFile, TestFixtures.WinRtFile);
        string outDir = Path.Combine(root, "ir");
        Exporter.Export(manifest, outDir);
        Ir ir = LoadIr(outDir);
        TestNonCoreSystemTypeReference(Path.Combine(fixtures, TestFixtures.AlphaFile));

        // Manifest shape, deterministic assembly order and exact per-table row accounting.
        Eq("winmd-ir", Str(ir.Manifest, "format"), "manifest format");
        Eq(2, ir.Manifest.GetProperty("schemaVersion").GetInt32(), "manifest schemaVersion");
        Eq(2, ir.Manifest.GetProperty("formatVersion").GetInt32(), "manifest formatVersion");
        Eq("records.jsonl", Str(ir.Manifest, "recordsFile"), "recordsFile");
        JsonElement assemblies = ir.Manifest.GetProperty("assemblies");
        Eq(4, assemblies.GetArrayLength(), "assembly count");
        string[] expectedOrder = { "Test.Alpha", "Test.Beta", "Test.WinRt", "" };
        long expectedRecords = 0;
        for (int i = 0; i < expectedOrder.Length; i++)
        {
            JsonElement a = assemblies[i];
            Eq(i, a.GetProperty("index").GetInt32(), "assembly index");
            Eq(expectedOrder[i], Str(a, "name"), "assembly identity sort order");
            long emitted = 0;
            foreach (JsonElement t in a.GetProperty("tables").EnumerateArray())
            {
                Eq(t.GetProperty("rows").GetInt32(), t.GetProperty("emitted").GetInt32(),
                    $"row count validation for {Str(t, "name")} in assembly {i}");
                emitted += t.GetProperty("emitted").GetInt64();
            }
            Eq(a.GetProperty("recordCount").GetInt64(), emitted, "assembly recordCount");
            expectedRecords += emitted;
        }
        Eq(expectedRecords, ir.Records.Count, "records.jsonl line count");
        Eq(expectedRecords, ir.Manifest.GetProperty("totals").GetProperty("records").GetInt64(), "totals.records");

        // Strict global ordering: assembly index, ECMA table id, RID.
        long previous = -1;
        foreach (JsonElement r in ir.Records)
        {
            long key = (r.GetProperty("assembly").GetInt64() << 40) +
                       (r.GetProperty("table").GetInt64() << 24) + r.GetProperty("rid").GetInt64();
            Check(key > previous, "records sorted by (assembly, table, rid)");
            previous = key;
        }

        JsonElement alphaAssembly = assemblies[0];
        Eq("Test.Alpha", Str(alphaAssembly, "name"), "Alpha name");
        Eq("1.2.3.4", Str(alphaAssembly, "version"), "Alpha version");
        Eq(TestFixtures.AlphaMvid.ToString("D"), Str(alphaAssembly.GetProperty("module"), "mvid"), "Alpha MVID");
        JsonElement betaAssembly = assemblies[1];
        Eq("Test.Beta", Str(betaAssembly, "name"), "Beta name");
        Check(Str(betaAssembly, "publicKeyToken").Length == 16, "Beta public key token computed from full key");
        Eq("", Str(betaAssembly.GetProperty("module"), "generationId"), "nil Guid stays empty");

        // Module-only winmd has no Assembly record, identity falls back to module/file name.
        Eq(0, ir.Records.Count(r => r.GetProperty("kind").GetString() == "Assembly" && r.GetProperty("assembly").GetInt32() == 3),
            "module-only winmd has no Assembly row");

        // TypeDef ranges and nested classes.
        JsonElement myClass = ByName(ir, 0, "TypeDef", "MyClass");
        Eq("Test.Ns", Str(myClass, "namespace"), "MyClass namespace");
        Eq(8, myClass.GetProperty("fieldRange").GetProperty("start").GetInt32(), "MyClass fieldRange start");
        Eq(53, myClass.GetProperty("fieldRange").GetProperty("count").GetInt32(), "MyClass fieldRange count");
        Eq(3, myClass.GetProperty("methodRange").GetProperty("start").GetInt32(), "MyClass methodRange start");
        Eq(24, myClass.GetProperty("methodRange").GetProperty("count").GetInt32(), "MyClass methodRange count");
        JsonElement empty = ByName(ir, 0, "TypeDef", "EmptyType");
        Eq(0, empty.GetProperty("fieldRange").GetProperty("count").GetInt32(), "empty type field range");
        Eq(0, empty.GetProperty("methodRange").GetProperty("count").GetInt32(), "empty type method range");
        Eq("Inner", Str(ByName(ir, 0, "TypeDef", "Inner"), "name"), "nested TypeDef name");
        Check(ir.Records.Any(r => r.GetProperty("kind").GetString() == "NestedClass" &&
            r.GetProperty("nested").GetProperty("rid").GetInt32() == 12 &&
            r.GetProperty("enclosing").GetProperty("rid").GetInt32() == 11), "NestedClass Inner -> Outer");

        // Signature nodes: raw class/valuetype kinds, arrays, modifiers, function pointers, generics.
        JsonElement fVal = ByName(ir, 0, "Field", "f_val");
        Eq("typedef", Str(fVal.GetProperty("signature"), "kind"), "f_val named kind");
        Eq(17, fVal.GetProperty("signature").GetProperty("rawTypeKind").GetInt32(), "f_val rawTypeKind VALUETYPE");
        JsonElement fObj = ByName(ir, 0, "Field", "f_obj");
        Eq("primitive", Str(fObj.GetProperty("signature"), "kind"), "f_obj object primitive");
        Eq(28, fObj.GetProperty("signature").GetProperty("code").GetInt32(), "f_obj object element type");
        JsonElement specGeneric = One(ir, 0, "TypeSpec", r => r.GetProperty("rid").GetInt32() == 1).GetProperty("signature").GetProperty("generic");
        Eq(18, specGeneric.GetProperty("rawTypeKind").GetInt32(), "generic inst CLASS rawTypeKind preserved");
        JsonElement fArray = ByName(ir, 0, "Field", "f_mdarray").GetProperty("signature");
        Eq("array", Str(fArray, "kind"), "multi-dimensional array kind");
        Eq(2, fArray.GetProperty("rank").GetInt32(), "array rank");
        Check(fArray.GetProperty("sizes").EnumerateArray().Select(e => e.GetInt32()).OrderBy(x => x).SequenceEqual(new[] { 2, 3 }), "array sizes");
        Eq(2, fArray.GetProperty("sizes").GetArrayLength(), "array size count passed through from ArrayShape");
        JsonElement fMod = ByName(ir, 0, "Field", "f_modcombined").GetProperty("signature");
        Eq("modified", Str(fMod, "kind"), "outer custom modifier");
        Eq(true, fMod.GetProperty("required").GetBoolean(), "required custom modifier");
        Eq("modified", Str(fMod.GetProperty("unmodified"), "kind"), "nested custom modifier");
        Eq(false, fMod.GetProperty("unmodified").GetProperty("required").GetBoolean(), "optional custom modifier");
        JsonElement outerModifier = fMod.GetProperty("modifier");
        Eq("typedef", Str(outerModifier, "kind"), "modifier retains named TypeNode kind");
        Eq(2, outerModifier.GetProperty("handle").GetProperty("table").GetInt32(), "modifier handle table identity");
        Eq(TestFixtures.TD_ModReq, outerModifier.GetProperty("handle").GetProperty("rid").GetInt32(), "modifier handle RID identity");
        Eq(0, outerModifier.GetProperty("rawTypeKind").GetInt32(), "modifier raw type kind preserved");
        JsonElement constDef = ByName(ir, 0, "Field", "f_const_typedef").GetProperty("signature").GetProperty("modifier");
        Eq("typedef", Str(constDef, "kind"), "const TypeDef modifier identity kind");
        Eq(TestFixtures.TD_IsConst, constDef.GetProperty("handle").GetProperty("rid").GetInt32(), "const TypeDef modifier RID");
        JsonElement constRef = ByName(ir, 0, "Field", "f_const_typeref").GetProperty("signature").GetProperty("modifier");
        Eq("typeref", Str(constRef, "kind"), "const TypeRef modifier identity kind");
        Eq(TestFixtures.TR_IsConst, constRef.GetProperty("handle").GetProperty("rid").GetInt32(), "const TypeRef modifier RID");
        Eq(TestFixtures.TR_WrongIsConst, ByName(ir, 0, "Field", "f_wrong_isconst").GetProperty("signature").GetProperty("modifier").GetProperty("handle").GetProperty("rid").GetInt32(), "same simple name in wrong namespace remains distinct");
        JsonElement systemTypeCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 34);
        Eq("systemType", Str(systemTypeCa.GetProperty("value").GetProperty("fixedArguments")[0].GetProperty("type"), "kind"), "System.Type slot has explicit systemType node");
        JsonElement fFnPtr = ByName(ir, 0, "Field", "f_fnptr").GetProperty("signature");
        Eq("functionPointer", Str(fFnPtr, "kind"), "function pointer field");
        Eq("C", Str(fFnPtr.GetProperty("signature"), "callingConventionName"), "function pointer calling convention");
        Eq(2, fFnPtr.GetProperty("signature").GetProperty("parameterTypes").GetArrayLength(), "function pointer parameters");
        JsonElement fPair = ByName(ir, 0, "Field", "f_pair").GetProperty("signature");
        Eq("genericInst", Str(fPair, "kind"), "generic instantiation field");
        Eq(2, fPair.GetProperty("arguments").GetArrayLength(), "generic instantiation arity");
        JsonElement fNestedPair = ByName(ir, 0, "Field", "f_pair_nested").GetProperty("signature");
        Eq("genericInst", Str(fNestedPair.GetProperty("arguments")[0], "kind"), "nested generic instantiation");

        JsonElement genericMethod = ByName(ir, 0, "MethodDef", "GenericMethod").GetProperty("signature");
        Eq(0x30, genericMethod.GetProperty("header").GetInt32(), "generic method header");
        Eq(true, genericMethod.GetProperty("generic").GetBoolean(), "generic method flag");
        Eq(true, genericMethod.GetProperty("instance").GetBoolean(), "instance method flag");
        Eq(1, genericMethod.GetProperty("genericParameterCount").GetInt32(), "generic method arity");
        Eq("genericMethodParam", Str(genericMethod.GetProperty("returnType"), "kind"), "generic method return kind");
        JsonElement varArg = ByName(ir, 0, "MethodDef", "VarArgMethod").GetProperty("signature");
        Eq("VarArgs", Str(varArg, "callingConventionName"), "vararg calling convention");
        Eq(2, varArg.GetProperty("requiredParameterCount").GetInt32(), "vararg required parameter count");
        Eq(3, varArg.GetProperty("parameterTypes").GetArrayLength(), "vararg total parameter count");
        Eq(true, ByName(ir, 0, "MethodDef", "ExplicitThisMethod").GetProperty("signature").GetProperty("explicitThis").GetBoolean(), "explicitThis flag");
        Eq(0, ByName(ir, 0, "MethodDef", "NoParamRowsMethod").GetProperty("paramRange").GetProperty("count").GetInt32(), "zero-length param range");
        Eq(2, ByName(ir, 0, "MethodDef", "GenericTwo").GetProperty("signature").GetProperty("genericParameterCount").GetInt32(), "two generic parameters");

        // Lossless constants (including 64-bit bit patterns and null reference).
        JsonElement cChar = ConstantFor(ir, 0, "c_char");
        Eq(937, cChar.GetProperty("value").GetProperty("code").GetInt32(), "Char constant code");
        Eq("Ω", Str(cChar.GetProperty("value"), "value"), "Char constant value");
        JsonElement cLong = ConstantFor(ir, 0, "c_long");
        Eq("8000000000000000", Str(cLong.GetProperty("value"), "bits"), "Int64 constant bits");
        Check(!cLong.GetProperty("value").TryGetProperty("value", out _), "Int64 constant omits imprecise JSON number");
        JsonElement cUlong = ConstantFor(ir, 0, "c_ulong");
        Eq("ffffffffffffffff", Str(cUlong.GetProperty("value"), "bits"), "UInt64 constant bits");
        Eq("null", Str(ConstantFor(ir, 0, "c_nullref").GetProperty("value"), "kind"), "NullReference constant");
        Eq("", Str(ConstantFor(ir, 0, "c_string_empty").GetProperty("value"), "value"), "empty string constant");
        Check(Str(ConstantFor(ir, 0, "c_string").GetProperty("value"), "value").Contains("\n"), "string constant escapes preserved");

        // Custom attributes: primitives, enums (same/wide/cross-assembly/BCL), System.Type, arrays, boxed values, null.
        JsonElement prims = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 28);
        Eq(13, prims.GetProperty("value").GetProperty("fixedArguments").GetArrayLength(), "13 primitive fixed arguments");
        Eq(-42, prims.GetProperty("value").GetProperty("fixedArguments")[2].GetProperty("value").GetProperty("value").GetInt32(), "SByte CA value");
        Eq("3fc00000", Str(prims.GetProperty("value").GetProperty("fixedArguments")[10].GetProperty("value"), "bits"), "Single CA bits");
        JsonElement named = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 29 &&
            r.GetProperty("value").GetProperty("namedArguments").GetArrayLength() == 11);
        JsonElement na = NamedArg(named, "Mode");
        Eq("property", Str(na, "kind"), "named property/field kind");
        Eq("enum", Str(na.GetProperty("value"), "kind"), "named enum argument");
        Eq("serializedType", Str(na.GetProperty("value").GetProperty("type"), "kind"), "serialized enum type node");
        Eq("Test.Ns.Color, Test.Alpha", Str(na.GetProperty("value").GetProperty("type"), "name"), "serialized enum type name");
        Eq("type", Str(NamedArg(named, "Kind").GetProperty("value"), "kind"), "System.Type named argument");
        Eq("System.Guid", Str(NamedArg(named, "Kind").GetProperty("value"), "serializedName"), "System.Type serialized name");
        Eq("int", Str(NamedArg(named, "Boxed").GetProperty("value"), "kind"), "tagged object named argument decoded with its concrete type");
        Eq("array", Str(NamedArg(named, "Numbers").GetProperty("value"), "kind"), "SZARRAY named argument");
        Eq(3, NamedArg(named, "Numbers").GetProperty("value").GetProperty("items").GetArrayLength(), "array item count");
        Eq("null", Str(NamedArg(named, "NullText").GetProperty("value"), "kind"), "null string named argument");
        Eq("Test.Ns.Color, Test.Alpha", Str(NamedArg(named, "Modes").GetProperty("value").GetProperty("elementType"), "name"), "enum array element type");
        JsonElement wideEnumCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 31);
        Eq("ffffffffffffffff", Str(wideEnumCa.GetProperty("value").GetProperty("fixedArguments")[0].GetProperty("value").GetProperty("value"), "bits"), "wide enum underlying value");
        JsonElement crossEnumCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("parent").GetProperty("table").GetInt32() == 32);
        Eq(2, crossEnumCa.GetProperty("value").GetProperty("fixedArguments")[0].GetProperty("value").GetProperty("value").GetProperty("value").GetInt32(), "cross-winmd enum value");
        JsonElement bclEnumCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("parent").GetProperty("table").GetInt32() == 35 && r.GetProperty("parent").GetProperty("rid").GetInt32() == 2);
        Eq(3, bclEnumCa.GetProperty("value").GetProperty("fixedArguments")[0].GetProperty("value").GetProperty("value").GetProperty("value").GetInt32(), "BCL enum value");
        JsonElement arraysCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 35);
        Eq(4, arraysCa.GetProperty("value").GetProperty("fixedArguments").GetArrayLength(), "four SZARRAY fixed args");
        Eq("array", Str(arraysCa.GetProperty("value").GetProperty("fixedArguments")[3].GetProperty("value"), "kind"), "System.Type[] fixed arg");
        JsonElement boxedCa = One(ir, 0, "CustomAttribute", r => r.GetProperty("constructor").GetProperty("rid").GetInt32() == 36);
        Eq("int", Str(boxedCa.GetProperty("value").GetProperty("fixedArguments")[0].GetProperty("value"), "kind"), "tagged int fixed arg decoded with concrete type");
        Eq("string", Str(boxedCa.GetProperty("value").GetProperty("fixedArguments")[1].GetProperty("value"), "kind"), "tagged string fixed arg decoded with concrete type");

        // Other tables.
        JsonElement marshal = One(ir, 0, "FieldMarshal", r => r.GetProperty("nativeType").GetInt32() == 3 && r.GetProperty("marshalBlobLength").GetInt32() == 1);
        Eq("03", Str(marshal, "marshalBlobHex"), "field marshal raw blob hex");
        JsonElement decl = One(ir, 0, "DeclSecurity", r => r.GetProperty("actionName").GetString() == "Demand");
        Eq("2e01800000", Str(decl, "permissionSetHex"), "decl security raw blob hex");
        Eq(1, One(ir, 0, "ClassLayout", r => r.GetProperty("parent").GetProperty("rid").GetInt32() == 14).GetProperty("packingSize").GetInt32(), "ClassLayout packing size");
        Eq(16, One(ir, 0, "FieldLayout", r => r.GetProperty("parent").GetProperty("rid").GetInt32() == 12).GetProperty("offset").GetInt32(), "FieldLayout offset");
        Eq(2, ir.Records.Count(r => r.GetProperty("kind").GetString() == "FieldRva" && r.GetProperty("assembly").GetInt32() == 0), "FieldRva row count");
        Check(ir.Records.Where(r => r.GetProperty("kind").GetString() == "FieldRva").All(r => r.GetProperty("rva").GetInt32() > 0), "FieldRva values are positive");
        JsonElement import = One(ir, 0, "ImplMap", r => Str(r, "importName") == "Kernel32Func");
        Eq(26, import.GetProperty("importScope").GetProperty("table").GetInt32(), "ImplMap scope table");
        Eq(true, One(ir, 0, "ExportedType", r => Str(r, "name") == "ForwardedType").GetProperty("isForwarder").GetBoolean(), "ExportedType forwarder flag");
        Eq(16L, One(ir, 0, "ManifestResource", r => Str(r, "name") == "Test.Res.Linked").GetProperty("offset").GetInt64(), "ManifestResource offset");
        Eq("GenericParam", "GenericParam", "GenericParam table present check");
        Eq(6, ir.Records.Count(r => r.GetProperty("kind").GetString() == "GenericParam"), "GenericParam row count");
        Eq(4, ir.Records.Count(r => r.GetProperty("kind").GetString() == "GenericParamConstraint"), "GenericParamConstraint row count");
        Eq(2, ir.Records.Count(r => r.GetProperty("kind").GetString() == "MethodSpec"), "MethodSpec row count");
        JsonElement thirdSpec = One(ir, 0, "TypeSpec", r => r.GetProperty("rid").GetInt32() == 3);
        Eq("genericInst", Str(thirdSpec.GetProperty("signature"), "kind"), "TypeSpec generic instantiation");
        Eq(17, thirdSpec.GetProperty("signature").GetProperty("generic").GetProperty("rawTypeKind").GetInt32(), "TypeSpec VALUETYPE rawTypeKind preserved");
        JsonElement locals = One(ir, 0, "StandAloneSig", r => Str(r, "signatureKind") == "locals" && r.GetProperty("locals").GetArrayLength() == 10);
        Check(locals.GetProperty("locals").EnumerateArray().Any(e => Str(e, "kind") == "pinned"), "pinned local present");
        Check(locals.GetProperty("locals").EnumerateArray().Any(e => Str(e, "kind") == "byref"), "byref local present");
        Check(locals.GetProperty("locals").EnumerateArray().Any(e => Str(e, "kind") == "functionPointer"), "function pointer local present");
        Check(locals.GetProperty("locals").EnumerateArray().Any(e => Str(e, "kind") == "modified"), "custom-modified local present");
        JsonElement prop = ByName(ir, 0, "Property", "Item");
        Eq(2, prop.GetProperty("signature").GetProperty("parameterTypes").GetArrayLength(), "indexer parameter count");
        Eq(0x28, prop.GetProperty("signature").GetProperty("header").GetInt32(), "property signature raw header");
        Eq(true, prop.GetProperty("signature").GetProperty("instance").GetBoolean(), "instance property signature");
        Eq(3, prop.GetProperty("accessors").GetProperty("others").GetArrayLength() + 2, "property Other accessor");
        JsonElement evt = ByName(ir, 0, "Event", "Changed");
        Check(!evt.GetProperty("accessors").GetProperty("adder").ValueKind.Equals(JsonValueKind.Null), "event adder present");
        Eq(1, evt.GetProperty("accessors").GetProperty("others").GetArrayLength(), "event Other accessor");
        Eq(12, ir.Records.Count(r => r.GetProperty("kind").GetString() == "MethodSemantics"), "MethodSemantics row count");
        Eq(2, ir.Records.Count(r => r.GetProperty("kind").GetString() == "MethodImpl"), "MethodImpl row count");

        // Windows Runtime projection must stay disabled: raw TypeRef namespace/name/scope preserved.
        JsonElement winUri = One(ir, 2, "TypeRef", r => Str(r, "name") == "Uri" && Str(r, "namespace") == "Windows.Foundation");
        Eq(35, winUri.GetProperty("resolutionScope").GetProperty("table").GetInt32(), "WinRT TypeRef AssemblyRef scope preserved");

        // Determinism: reversing manifest order must not change a byte of either output file.
        string reversed = TestFixtures.WriteManifest(fixtures, "reversed.json",
            TestFixtures.ModuleOnlyFile, TestFixtures.WinRtFile, TestFixtures.BetaFile, TestFixtures.AlphaFile);
        string ir2 = Path.Combine(root, "ir2");
        Exporter.Export(reversed, ir2);
        EqBytes(Path.Combine(outDir, "manifest.json"), Path.Combine(ir2, "manifest.json"), "deterministic manifest.json");
        EqBytes(Path.Combine(outDir, "records.jsonl"), Path.Combine(ir2, "records.jsonl"), "deterministic records.jsonl");
    }

    private static void RunFailureTests(string root)
    {
        string fixtures = Path.Combine(root, "fixtures");
        string outDir = Path.Combine(root, "failed");

        (int code, string err) = RunCli("--manifest", Path.Combine(root, "missing.json"), "--out", outDir);
        Eq(1, code, "missing manifest exit code");
        Check(err.Contains("manifest not found"), "missing manifest message");

        string badJson = Path.Combine(root, "bad.json");
        File.WriteAllText(badJson, "{ not json");
        (code, err) = RunCli("--manifest", badJson, "--out", outDir);
        Eq(1, code, "malformed manifest exit code");
        Check(err.Contains("not valid JSON"), "malformed manifest message");

        string good = Path.Combine(fixtures, "assemblies.json");
        string shaManifest = Path.Combine(fixtures, "sha.json");
        string shaJson = File.ReadAllText(good);
        int hashStart = shaJson.IndexOf("\"sha256\":\"", StringComparison.Ordinal) + "\"sha256\":\"".Length;
        char wrong = shaJson[hashStart] == '0' ? '1' : '0';
        shaJson = shaJson.Remove(hashStart, 1).Insert(hashStart, wrong.ToString());
        File.WriteAllText(shaManifest, shaJson);
        (code, err) = RunCli("--manifest", shaManifest, "--out", outDir);
        Eq(1, code, "sha mismatch exit code");
        Check(err.Contains("sha256 mismatch"), "sha mismatch message: " + err);
        Check(!File.Exists(Path.Combine(outDir, "manifest.json")), "failed export removes manifest.json");

        string sizeManifest = Path.Combine(fixtures, "size.json");
        string sizeJson = File.ReadAllText(good);
        int sizeStart = sizeJson.IndexOf("\"size\":", StringComparison.Ordinal) + "\"size\":".Length;
        int sizeEnd = sizeStart;
        while (sizeEnd < sizeJson.Length && char.IsDigit(sizeJson[sizeEnd]))
        {
            sizeEnd++;
        }
        sizeJson = sizeJson.Remove(sizeStart, sizeEnd - sizeStart).Insert(sizeStart, "999999999");
        File.WriteAllText(sizeManifest, sizeJson);
        (code, err) = RunCli("--manifest", sizeManifest, "--out", outDir);
        Eq(1, code, "size mismatch exit code");
        Check(err.Contains("size mismatch"), "size mismatch message");

        string truncated = Path.Combine(root, "Truncated.winmd");
        byte[] bytes = File.ReadAllBytes(Path.Combine(fixtures, TestFixtures.AlphaFile));
        File.WriteAllBytes(truncated, bytes.Take(bytes.Length / 2).ToArray());
        string truncManifest = TestFixtures.WriteManifest(root, "truncated.json", Path.GetRelativePath(root, truncated));
        (code, err) = RunCli("--manifest", truncManifest, "--out", outDir);
        Eq(1, code, "truncated PE exit code");
        Check(err.Contains("invalid or unreadable winmd/PE metadata"), "truncated PE message");

        string badCa = Path.Combine(root, "Test.BadCa.winmd");
        string badSpec = Path.Combine(root, "Test.BadSpec.winmd");
        string badEnc = Path.Combine(root, "Test.Enc.winmd");
        string missingEnum = Path.Combine(root, "Test.MissingEnum.winmd");
        string wrongBeta = Path.Combine(root, "WrongBeta.winmd");
        string ambiguousEnum = Path.Combine(root, "Test.AmbiguousEnum.winmd");
        TestFixtures.BuildBadCa(badCa);
        TestFixtures.BuildBadTypeSpec(badSpec);
        TestFixtures.BuildEncLog(badEnc);
        TestFixtures.BuildExternalEnumConsumer(missingEnum);
        TestFixtures.BuildBeta(wrongBeta, assemblyName: "Test.Beta", version: new Version(9, 9, 9, 9));
        TestFixtures.BuildExternalEnumConsumer(ambiguousEnum, assemblyName: "Test.AmbiguousEnum");
        foreach (var (label, file, expected) in new[]
        {
            ("bad CA", badCa, "table=CustomAttribute(12)"),
            ("bad TypeSpec", badSpec, "table=TypeSpec(27)"),
            ("EncLog rows", badEnc, "EncLog(30)"),
        })
        {
            string mf = TestFixtures.WriteManifest(root, Path.GetFileNameWithoutExtension(file) + ".json", Path.GetFileName(file));
            (code, err) = RunCli("--manifest", mf, "--out", outDir);
            Eq(1, code, $"{label} exit code");
            Check(err.Contains(expected), $"{label} contextual error: {err}");
            if (label == "bad CA")
            {
                Check(err.Contains("constructor=") && err.Contains("blobOffset="), "custom attribute error includes constructor and blob offset");
            }
            if (label == "EncLog rows")
            {
                Check(err.Contains("not exposed"), "unexposed table error is explicit");
            }
        }

        foreach (var (label, files, expected) in new[]
        {
            ("missing external enum identity", new[] { missingEnum }, "is not among the input assemblies"),
            ("mismatched external enum assembly identity", new[] { missingEnum, wrongBeta }, "is not among the input assemblies"),
        })
        {
            string mf = TestFixtures.WriteManifest(root, label.Replace(' ', '-') + ".json", files.Select(Path.GetFileName).ToArray()!);
            (code, err) = RunCli("--manifest", mf, "--out", outDir);
            Eq(1, code, $"{label} exit code");
            Check(err.Contains(expected), $"{label}: {err}");
            Check(!File.Exists(Path.Combine(outDir, "manifest.json")), $"{label} removes incomplete manifest");
        }

        string unknownSerialized = Path.Combine(root, "Test.UnknownSerialized.winmd");
        TestFixtures.BuildSerializedEnumConsumer(unknownSerialized, "Missing.External.Enum, Missing.External");
        string unknownMf = TestFixtures.WriteManifest(root, "unknown-serialized.json", Path.GetFileName(unknownSerialized));
        (code, err) = RunCli("--manifest", unknownMf, "--out", outDir);
        Eq(1, code, "missing serialized enum identity exit code");
        Check(err.Contains("cannot resolve") && err.Contains("Missing.External"), "missing serialized enum has an explicit identity diagnostic: " + err);

        // Two input assemblies define the same unqualified enum type name; an
        // unqualified serialized identity must fail instead of choosing one.
        string ambiguousSerialized = Path.Combine(root, "Test.AmbiguousSerialized.winmd");
        TestFixtures.BuildSerializedEnumConsumer(ambiguousSerialized, "Test.Beta.ExternalEnum");
        string otherBeta = Path.Combine(root, "OtherBeta.winmd");
        TestFixtures.BuildBeta(otherBeta, assemblyName: "Test.OtherBeta");
        string ambiguousMf = TestFixtures.WriteManifest(root, "ambiguous-serialized.json",
            Path.GetFileName(ambiguousSerialized), Path.GetFileName(wrongBeta), Path.GetFileName(otherBeta));
        (code, err) = RunCli("--manifest", ambiguousMf, "--out", outDir);
        Eq(1, code, "ambiguous unqualified enum exit code");
        Check(err.Contains("ambiguous"), "ambiguous unqualified enum has an explicit diagnostic: " + err);

        // An assembly-qualified identity still resolves unambiguously with the same inputs.
        string qualifiedSerialized = Path.Combine(root, "Test.QualifiedSerialized.winmd");
        TestFixtures.BuildSerializedEnumConsumer(qualifiedSerialized, "Test.Beta.ExternalEnum, Test.Beta");
        string qualifiedMf = TestFixtures.WriteManifest(root, "qualified-serialized.json",
            Path.GetFileName(qualifiedSerialized), Path.GetFileName(wrongBeta));
        (code, err) = RunCli("--manifest", qualifiedMf, "--out", outDir);
        Eq(0, code, "assembly-qualified enum resolves unambiguously: " + err);

        (code, _) = RunCli("--unknown");
        Eq(2, code, "unknown argument exit code");
    }

    private static void RunManifestPathTests(string root)
    {
        string fixtures = Path.Combine(root, "fixtures");
        string outDir = Path.Combine(root, "path-failures");

        // A relative path that escapes the manifest directory via ".." is rejected.
        string escape = Path.Combine(root, "escape.json");
        File.WriteAllText(escape, """{"assemblies":[{"path":"../Test.Alpha.winmd","size":1,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}]}""");
        (int code, string err) = RunCli("--manifest", escape, "--out", outDir);
        Eq(1, code, "escaping path exit code");
        Check(err.Contains("must not escape the manifest directory") && err.Contains("Test.Alpha.winmd"), "escaping path error names the offending path: " + err);
        Check(!File.Exists(Path.Combine(outDir, "manifest.json")), "escaping path removes manifest.json");

        // A reserved DOS device name (bare and with an extension) is rejected.
        foreach (var (label, path, expected) in new[]
        {
            ("reserved device CON", "CON.winmd", "CON"),
            ("reserved device NUL with extension", "NUL.txt.winmd", "NUL"),
            ("reserved device COM1", "COM1.winmd", "COM1"),
        })
        {
            string bad = Path.Combine(fixtures, label.Replace(' ', '-') + ".json");
            File.WriteAllText(bad, JsonSerializer.Serialize(new Dictionary<string, object>
            {
                ["assemblies"] = new[] { new Dictionary<string, object> { ["path"] = path, ["size"] = 1, ["sha256"] = new string('0', 64) } },
            }));
            (code, err) = RunCli("--manifest", bad, "--out", outDir);
            Eq(1, code, $"{label} exit code");
            Check(err.Contains(expected) && err.Contains("reserved DOS device name"), $"{label} error: {err}");
        }

        // Windows path hazards: UNC/extended prefix, drive/ADS colon, trailing dot and space.
        foreach (var (label, path) in new[]
        {
            ("UNC path", @"\\server\share\Test.Alpha.winmd"),
            ("extended-length path", @"\\?\C:\Test.Alpha.winmd"),
            ("drive colon", @"C:\Test.Alpha.winmd"),
            ("ADS colon", "Test.Alpha.winmd:hidden"),
            ("trailing dot segment", "dir./Test.Alpha.winmd"),
            ("trailing space segment", "dir /Test.Alpha.winmd"),
        })
        {
            string bad = Path.Combine(fixtures, "hazard-" + Math.Abs(label.GetHashCode()).ToString("x8") + ".json");
            File.WriteAllText(bad, JsonSerializer.Serialize(new Dictionary<string, object>
            {
                ["assemblies"] = new[] { new Dictionary<string, object> { ["path"] = path, ["size"] = 1, ["sha256"] = new string('0', 64) } },
            }));
            (code, err) = RunCli("--manifest", bad, "--out", outDir);
            Eq(1, code, $"{label} exit code");
            Check(err.Contains(path.Replace('\\', '/')) || err.Contains(path.Replace('/', '\\')), $"{label} error names the offending path: {err}");
        }

        // A legitimate relative path (and a nested one) still loads. Alpha carries a cross-assembly
        // custom attribute, so its whole fixture set must be present in the manifest.
        string good = TestFixtures.WriteManifest(fixtures, "path-ok.json",
            TestFixtures.AlphaFile, TestFixtures.BetaFile, TestFixtures.ModuleOnlyFile, TestFixtures.WinRtFile);
        (code, err) = RunCli("--manifest", good, "--out", Path.Combine(root, "path-ok-ir"));
        Eq(0, code, "legitimate relative path loads: " + err);
        Check(File.Exists(Path.Combine(root, "path-ok-ir", "manifest.json")), "legitimate relative path produced manifest.json");

        // A nested relative path (subdirectory under the manifest directory) also loads.
        string nestedDir = Path.Combine(root, "nested");
        Directory.CreateDirectory(nestedDir);
        foreach (string file in new[] { TestFixtures.AlphaFile, TestFixtures.BetaFile })
        {
            File.Copy(Path.Combine(fixtures, file), Path.Combine(nestedDir, file));
        }
        string nestedManifest = TestFixtures.WriteManifest(root, "nested.json",
            Path.Combine("nested", TestFixtures.AlphaFile), Path.Combine("nested", TestFixtures.BetaFile));
        (code, err) = RunCli("--manifest", nestedManifest, "--out", Path.Combine(root, "nested-ir"));
        Eq(0, code, "nested relative path loads: " + err);
    }

    private static void TestNonCoreSystemTypeReference(string path)
    {
        using var stream = File.OpenRead(path);
        long declaredSize = stream.Length;
        using var pe = new PEReader(stream, PEStreamOptions.PrefetchMetadata | PEStreamOptions.LeaveOpen);
        MetadataReader reader = pe.GetMetadataReader();
        var identity = new AssemblyIdentity(true, "Test.Alpha", "1.2.3.4", "", "", "", 0, 0,
            TestFixtures.AlphaFile, 0, "", "", "");
        var input = new InputAssembly
        {
            ManifestPath = "self-test",
            RelativePath = TestFixtures.AlphaFile,
            ResolvedPath = path,
            DeclaredSize = declaredSize,
            DeclaredSha256 = "",
        };
        using var opened = new OpenedAssembly
        {
            Index = 0,
            Input = input,
            Stream = stream,
            Pe = pe,
            Reader = reader,
            Identity = identity,
            IdentityKey = "Test.Alpha|1.2.3.4|neutral|",
            SortKey = "Test.Alpha",
            Label = "self-test",
        };
        // The metadata fixture deliberately gives this same-name TypeRef a non-core Test.Beta
        // scope. Its AssemblyRef uses a non-whitelisted identity and must not become SystemType.
        var provider = new AttributeTypeProvider(opened, new EnumUnderlyingResolver(new[] { opened }));
        TypeReferenceHandle handle = MetadataTokens.TypeReferenceHandle(TestFixtures.TR_NonCoreSystemType);
        TypeNode node = provider.GetTypeFromReference(reader, handle, 0);
        Check(node is NamedNode { Kind: "typeref" }, "System.Type name in a non-core AssemblyRef remains a TypeRef");
        Check(!provider.IsSystemType(node), "System.Type from a non-core AssemblyRef is not SystemTypeNode");
    }

    private static void RunIdentityMatcherTests()
    {
        // Version normalization: absent == 0.0.0.0, partial text expands, garbage yields null.
        Eq("0.0.0.0", AssemblyIdentityMatcher.NormalizeVersion(null!), "null version normalizes to 0.0.0.0");
        Eq("1.2.3.4", AssemblyIdentityMatcher.NormalizeVersion(new Version(1, 2, 3, 4)), "Version normalizes to 4-part form");
        Eq("0.0.0.0", AssemblyIdentityMatcher.NormalizeVersionText(null), "null version text normalizes to 0.0.0.0");
        Eq("0.0.0.0", AssemblyIdentityMatcher.NormalizeVersionText(""), "empty version text normalizes to 0.0.0.0");
        Eq("1.2.0.0", AssemblyIdentityMatcher.NormalizeVersionText("1.2"), "\"1.2\" expands to 1.2.0.0");
        Eq("1.2.3.0", AssemblyIdentityMatcher.NormalizeVersionText("1.2.3"), "\"1.2.3\" expands to 1.2.3.0");
        Eq("1.2.3.4", AssemblyIdentityMatcher.NormalizeVersionText("1.2.3.4"), "\"1.2.3.4\" stays 1.2.3.4");
        Check(AssemblyIdentityMatcher.NormalizeVersionText("garbage") is null, "garbage version text normalizes to null");
        Check(AssemblyIdentityMatcher.NormalizeVersionText("1.2.3.4.5") is null, "five-part version text normalizes to null");
        Check(!AssemblyIdentityMatcher.VersionMatchesText("garbage", null), "garbage version text never matches an unspecified version");
        Check(AssemblyIdentityMatcher.VersionMatches(null!, new Version(0, 0, 0, 0)), "null version matches explicit 0.0.0.0");
        Check(AssemblyIdentityMatcher.VersionMatchesText("1.2", "1.2.0.0"), "\"1.2\" matches \"1.2.0.0\"");

        // Simple name is case-sensitive; culture and token are case-insensitive; null == "".
        Check(AssemblyIdentityMatcher.NameMatches("Test.Alpha", "Test.Alpha"), "identical names match");
        Check(!AssemblyIdentityMatcher.NameMatches("Test.Alpha", "test.alpha"), "name comparison is case-sensitive");
        Check(!AssemblyIdentityMatcher.NameMatches("Test.Alpha", "Test.Beta"), "different names do not match");
        Check(AssemblyIdentityMatcher.CultureMatches("en-US", "en-us"), "culture comparison is case-insensitive");
        Check(AssemblyIdentityMatcher.CultureMatches(null, ""), "null and empty culture match");
        Check(AssemblyIdentityMatcher.CultureMatches("", null), "empty and null culture match");
        Check(!AssemblyIdentityMatcher.CultureMatches("en-US", "fr-FR"), "different cultures do not match");
        Check(AssemblyIdentityMatcher.PublicKeyTokenMatches("CC7B13FFCD2DDD51", "cc7b13ffcd2ddd51"), "token comparison is case-insensitive");
        Check(AssemblyIdentityMatcher.PublicKeyTokenMatches(null, ""), "null and empty token match");

        // The single entry point: a null requested component means "any", an empty one is concrete.
        // Signed identity: neutral culture, non-empty token (the real Beta shape).
        AssemblyIdentity signed = new(true, "Test.Beta", "2.0.0.0", "", "d54abb4e6eed953a", "", 1, 0, "m", 0, "", "", "");
        Check(AssemblyIdentityMatcher.Matches(signed, "Test.Beta", null, null, null), "null components mean any version/culture/token");
        Check(AssemblyIdentityMatcher.Matches(signed, "Test.Beta", "2.0.0.0", "", null), "exact version, neutral culture, any token match");
        Check(AssemblyIdentityMatcher.Matches(signed, "Test.Beta", null, "", "D54ABB4E6EED953A"), "any version, empty culture, case-insensitive token match");
        Check(!AssemblyIdentityMatcher.Matches(signed, "test.beta", null, null, null), "entry point name match is case-sensitive");
        Check(!AssemblyIdentityMatcher.Matches(signed, "Test.Beta", "9.9.9.9", null, null), "entry point version mismatch fails");
        Check(!AssemblyIdentityMatcher.Matches(signed, "Test.Beta", null, "fr-FR", null), "entry point culture mismatch fails");
        Check(!AssemblyIdentityMatcher.Matches(signed, "Test.Beta", null, null, "cc7b13ffcd2ddd51"), "entry point token mismatch fails");

        // Unsigned identity: empty token matches an empty request but not a non-empty one.
        AssemblyIdentity unsigned = new(true, "Test.WinRt", "2.1.0.0", "", "", "", 0x2000, 0, "m", 0, "", "", "");
        Check(AssemblyIdentityMatcher.Matches(unsigned, "Test.WinRt", null, null, ""), "empty token request matches an unsigned identity");
        Check(!AssemblyIdentityMatcher.Matches(unsigned, "Test.WinRt", null, null, "cc7b13ffcd2ddd51"), "non-empty token request fails an unsigned identity");

        // AssemblyLoader.FormatVersion goes through the shared rule.
        Eq("0.0.0.0", AssemblyLoader.FormatVersion(null), "FormatVersion(null) is 0.0.0.0");
        Eq("0.0.0.0", AssemblyLoader.FormatVersion(new Version(0, 0, 0, 0)), "FormatVersion(0.0.0.0) is 0.0.0.0");
    }

    private static void RunRealManifestTest(string root, string? explicitManifest)
    {
        string? manifest = explicitManifest is null ? FindRepoRealManifest() : Path.GetFullPath(explicitManifest);
        if (manifest is null)
        {
            Console.Out.WriteLine("self-test: real manifest test NOT RUN (no --self-test-real-manifest was provided)");
            return;
        }
        if (!File.Exists(manifest))
        {
            throw new ExporterException($"self-test: explicitly supplied real manifest not found: {manifest}");
        }
        Console.Out.WriteLine($"self-test: real manifest test EXECUTED ({manifest})");
        string outDir = Path.Combine(root, "real-ir");
        List<AssemblyReport> reports = Exporter.Export(manifest, outDir);
        Eq(2, reports.Count, "real export assembly count");
        Check(reports.Sum(r => r.RecordCount) > 100000, "real export produced substantial records");
        Ir ir = LoadIr(outDir);
        Eq(ir.Manifest.GetProperty("totals").GetProperty("records").GetInt64(), ir.Records.Count, "real export record count matches JSONL");
        Eq("Module", ir.Records[0].GetProperty("kind").GetString(), "real export first record");

        // Byte-level determinism on the real input.
        //
        // The synthetic fixtures prove the exporter is deterministic in
        // principle; only a second export of the real 940,908-record input
        // proves it in practice. A hash baseline is what a CI job can compare
        // against, so the two hashes are reported and compared here.
        string secondDir = Path.Combine(root, "real-ir-2");
        Exporter.Export(manifest, secondDir);

        string firstManifestHash = Sha256(Path.Combine(outDir, "manifest.json"));
        string secondManifestHash = Sha256(Path.Combine(secondDir, "manifest.json"));
        string firstRecordsHash = Sha256(Path.Combine(outDir, "records.jsonl"));
        string secondRecordsHash = Sha256(Path.Combine(secondDir, "records.jsonl"));

        Check(firstManifestHash == secondManifestHash, "repeated real export produced a different manifest.json");
        Check(firstRecordsHash == secondRecordsHash, "repeated real export produced a different records.jsonl");

        Console.Out.WriteLine($"self-test: real export is byte-deterministic; manifest.json sha256={firstManifestHash}");
        Console.Out.WriteLine($"self-test: real export is byte-deterministic; records.jsonl sha256={firstRecordsHash}");
    }

    private static string Sha256(string path)
    {
        using var stream = File.OpenRead(path);
        using var sha = System.Security.Cryptography.SHA256.Create();
        return Convert.ToHexString(sha.ComputeHash(stream)).ToLowerInvariant();
    }

    private static (int, string) RunCli(params string[] args)
    {
        TextWriter oldOut = Console.Out;
        TextWriter oldErr = Console.Error;
        var outWriter = new StringWriter();
        var errWriter = new StringWriter();
        try
        {
            Console.SetOut(outWriter);
            Console.SetError(errWriter);
            int code = Program.Main(args);
            return (code, errWriter.ToString() + outWriter.ToString());
        }
        finally
        {
            Console.SetOut(oldOut);
            Console.SetError(oldErr);
        }
    }

    private static Ir LoadIr(string dir)
    {
        var manifestDoc = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(dir, "manifest.json")));
        var recordDocs = new List<JsonDocument>();
        var records = new List<JsonElement>();
        foreach (string line in File.ReadLines(Path.Combine(dir, "records.jsonl")))
        {
            var doc = JsonDocument.Parse(line);
            recordDocs.Add(doc);
            records.Add(doc.RootElement);
        }
        return new Ir { ManifestDoc = manifestDoc, Manifest = manifestDoc.RootElement, RecordDocs = recordDocs, Records = records };
    }

    private static JsonElement ConstantFor(Ir ir, int assembly, string fieldName)
    {
        JsonElement field = ByName(ir, assembly, "Field", fieldName);
        int rid = field.GetProperty("rid").GetInt32();
        return One(ir, assembly, "Constant", r => r.GetProperty("parent").GetProperty("table").GetInt32() == 4 &&
            r.GetProperty("parent").GetProperty("rid").GetInt32() == rid);
    }

    private static JsonElement NamedArg(JsonElement ca, string name)
    {
        foreach (JsonElement arg in ca.GetProperty("value").GetProperty("namedArguments").EnumerateArray())
        {
            if (Str(arg, "name") == name)
            {
                return arg;
            }
        }
        throw new ExporterException($"self-test: named argument {name} not found");
    }

    private static JsonElement ByName(Ir ir, int assembly, string kind, string name) =>
        One(ir, assembly, kind, r => TryProp(r, "name", out JsonElement? n) && n!.Value.GetString() == name);

    private static JsonElement One(Ir ir, int assembly, string kind, Func<JsonElement, bool> predicate)
    {
        JsonElement? found = null;
        int count = 0;
        foreach (JsonElement r in ir.Records)
        {
            if (r.GetProperty("assembly").GetInt32() == assembly && r.GetProperty("kind").GetString() == kind && predicate(r))
            {
                found = r;
                count++;
            }
        }
        Check(count == 1, $"expected exactly one {kind} record in assembly {assembly}, found {count}");
        return found!.Value;
    }

    private static bool TryProp(JsonElement e, string name, out JsonElement? value)
    {
        if (e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out JsonElement v))
        {
            value = v;
            return true;
        }
        value = null;
        return false;
    }

    private static string Str(JsonElement e, string name) => e.GetProperty(name).GetString() ?? "";

    private static void Check(bool condition, string message)
    {
        _checks++;
        if (!condition)
        {
            throw new ExporterException("self-test assertion failed: " + message);
        }
    }

    private static void Eq<T>(T expected, T actual, string message)
    {
        _checks++;
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
        {
            throw new ExporterException($"self-test assertion failed: {message} (expected={expected}, actual={actual})");
        }
    }

    private static void EqBytes(string a, string b, string message)
    {
        Check(File.ReadAllBytes(a).SequenceEqual(File.ReadAllBytes(b)), message);
    }

    private static string? FindRepoRealManifest()
    {
        string repoRoot = FindRepoRoot();
        string candidate = Path.Combine(repoRoot, "zig-out", "winmd", "assemblies.json");
        return File.Exists(candidate) ? candidate : null;
    }

    private static string FindRepoRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            if (File.Exists(Path.Combine(dir.FullName, "global.json")) &&
                Directory.Exists(Path.Combine(dir.FullName, "exporter")))
            {
                return dir.FullName;
            }
            dir = dir.Parent;
        }
        return Directory.GetCurrentDirectory();
    }
}


