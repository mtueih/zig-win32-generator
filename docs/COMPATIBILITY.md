# Compatibility matrix

This document describes what the generated Win32 bindings are compatible with, what
is verified, and — just as importantly — what is **not** covered.

The generated bindings are a low-level projection of the pinned metadata: namespaces,
types, calling conventions, and explicit layout are preserved, and no high-level
abstraction is added.

## 1. Compatibility matrix

| Dimension | Value | Notes |
| --- | --- | --- |
| **win32metadata version** | `71.0.52-preview` | Pinned in [`lock.json`](../lock.json) together with the nupkg SHA-256 `1f1ea98e975ae864619267f4fd8e82b29e58f2658f1057b986a92af2355d1bb6`. The generator only ever consumes this exact release. |
| **Zig version (generator anchor)** | `0.17.1` | Pinned in [`lock.json`](../lock.json) as `zig_version`. The generator's `build.zig` refuses to build with any other version, because the exact compiler version is what keeps the generated output byte-for-byte reproducible. The anchor moves with every verified compiler upgrade. |
| **Zig version (package floor)** | `0.17.0` | Pinned in [`lock.json`](../lock.json) as `package_minimum_zig_version` and written to the generated package's `build.zig.zon` `.minimum_zig_version`. The package builds with any Zig at or above the floor; its `build.zig` refuses only older compilers and notes when the building compiler differs from the anchor, because the comptime layout assertions re-verify the ABI on whichever compiler builds the tree. The floor rises only when a Zig release changes what the generated sources can parse, and that change is made explicitly rather than inferred from the anchor. |
| **.NET SDK version** | `10.0.405` | Pinned in [`lock.json`](../lock.json) as `dotnet_sdk_version` and used by the `verify` workflow. The exporter has no NuGet dependencies, so the SDK version is the only .NET input that can change the output. |
| **Generator IR schema** | v2 | `manifest.json` + `records.jsonl` with `schemaVersion`/`formatVersion` = 2. v2 adds `systemType` and full named identity for custom modifiers. Legacy unversioned v1 IR is still accepted by the loader, with stricter shape checks. The structural contract is published as a JSON Schema (draft 2020-12) in `schema/ir-v2.schema.json`; the Zig loader in `src/ir.zig` remains authoritative for the semantic checks (RID order, handle targets, count agreement) that a JSON Schema cannot express. |
| **Target architecture: x86** | Supported | `x86-windows-gnu`. All-namespace compile check and ABI cross-check both run for this target. |
| **Target architecture: x86_64** | Supported | `x86_64-windows-gnu`. This is also the only target on which the runtime smoke test executes (Windows x86_64 required). |
| **Target architecture: aarch64** | Supported, with documented gaps | `aarch64-windows-gnu`. The all-namespace compile check and the ABI cross-check both run for this target, but the metadata does not declare ARM64-specific variants of some records; see section 2. |
| **Windows SDK version (default oracle)** | Zig's bundled Windows headers | The default ABI oracle is the GNU-compatible Windows headers that ship with the pinned Zig toolchain. The headers are used through `zig cc`, and the repository does not pin a specific Windows SDK release. |
| **Windows SDK version (optional oracle)** | Any installed SDK | `tools/Test-Abi.ps1 -SdkIncludeDir <dir>` cross-checks against a real Windows SDK include tree instead. `<dir>` must contain `um/windows.h` and `shared/wtypes.h`; the directory's leaf name is recorded as the SDK version in the report. This is an *additional* oracle, not a requirement for the default check. |
| **`WIN32_WINNT` baseline** | `0x0A00` | The ABI oracle's C side compiles with this value and asserts it (`_Static_assert(WIN32_WINNT == 0x0A00, ...)`). The value is recorded in `zig-out/reports/abi.json` under `macros`. |
| **`NTDDI_VERSION` baseline** | `0x0A000000` | Same as above: asserted in the C oracle and recorded in the report under `macros`. |
| **Package metadata** | `win32-manifest.json` | Each generated package records `bindingVersion`, `metadataVersion`, `zigVersion`, `nupkgSha256`, `irSchemaVersion`, `generatorCommit`, `irManifestSha256` and `irRecordsSha256`, so a consumer can tell exactly which inputs and which generator produced it. |

### ABI report schema

`tools/Test-Abi.ps1` writes `zig-out/reports/abi.json` with the schema
`win32zig-abi-coverage-v1`. It contains the Zig version, the SDK mode and version
actually used, the macro baseline, the covered categories, per-item evidence, a
per-target result list, and an explicit `uncovered` list.

## 2. Architecture-specific gaps

### `ARM64_NT_CONTEXT` is not emitted for aarch64

The pinned metadata declares `ARM64_NT_CONTEXT` with a `SupportedArchitecture` mask of
**x86 and x64 only**. The generator therefore emits it as:

```zig
pub const ARM64_NT_CONTEXT = switch (builtin.target.cpu.arch) {
    .x86 => ARM64_NT_CONTEXT__x86_x64,
    .x86_64 => ARM64_NT_CONTEXT__x86_x64,
    else => @compileError("ARM64_NT_CONTEXT is not supported on this architecture"),
};
```

No ARM64 variant is invented. In the ABI report this appears in the `uncovered` list
with status `uncovered-metadata-gap`, and the fact list in `test/abi_dump.zig` skips
it under `if (builtin.target.cpu.arch != .aarch64)`.

### SIMD alignment overrides

`M128A` and `ARM64_NT_NEON128` are 16-byte aligned in the Windows SDK
(`DECLSPEC_ALIGN(16)`), but the metadata does not carry that alignment. The generator
applies a closed, audited override for exactly these two names in
`Windows.Win32.System.Diagnostics.Debug`; the ABI report records the observed
alignment of the generated binding and marks the evidence as `audited-override` when
it is 16, or as a mismatch otherwise. This is not a general name-based heuristic.

## 3. Out of scope

The following are **not** part of this project and are not covered by any of the
verification in this repository:

| Out of scope | Why |
| --- | --- |
| **WinRT / Windows Runtime projections** | The metadata is read with Windows Runtime projections disabled (`GetMetadataReader(MetadataReaderOptions.None)`), so raw names, type kinds, and scopes are preserved rather than projected. |
| **Windows App SDK** | Not consumed, referenced, or generated. |
| **WinUI 3** | Not consumed, referenced, or generated. |
| **ARM64EC** | Not a supported target. The supported targets are x86, x86_64, and aarch64. |
| **CHPE** (Compiled Hybrid Portable Executable) | Not a supported target and not modelled. |
| **COM ergonomics** | The generator emits raw ABI signatures. COM array capacity checking exists in the runtime test only; no ergonomic wrappers are generated. |
| **Bit-field members** | The metadata carries a bit-field's storage unit but not its individual fields. A record with bit-fields is generated with its storage units, so its **layout** is correct and the ABI oracle checks it, but the individual bits are not exposed as separate members. A caller reads them from the storage unit. 50 fields in the pinned metadata are affected. |

A handful of external WinRT types that the Win32 metadata references but that this
package does not emit are listed explicitly as closed external projections in
`src/overrides.zig`. Any other unresolved named type is a generation error.

## 4. Honest limits of the ABI evidence

There are two ABI oracles, and they prove different things.

**The exhaustive oracle compares every generated record with the SDK headers.**
The generator writes an ABI manifest that states the predicted size, alignment
and field offset of every record on every architecture
(`zig-out/reports/abi-manifest.json`), and `tools/Test-AbiExhaustive.ps1`
compiles each of those facts as a C `_Static_assert` against the SDK headers.
This is what found the `SLIST_ENTRY` and `MEMORY_BASIC_INFORMATION64`
alignment defects that the curated sample had missed.

**The curated oracle checks what the exhaustive oracle cannot express.** The
exhaustive oracle compares a record's size, alignment and field offsets. It
cannot express a synthetic C structure for an anonymous nested union, and it
cannot compare a function's calling convention with the SDK's own macro. So
`tools/Test-Abi.ps1` still checks those, together with the packing boundaries
and the exported function signatures.

A passing `tools/Test-AbiExhaustive.ps1` run means every record the SDK
headers declare has been compared with them. It does **not** mean every
generated declaration is ABI-correct: the function signatures are still
covered by the curated sample, and the records the headers do not declare are
covered by neither.

### What the exhaustive oracle covers

- the size and alignment of every record the SDK headers declare;
- the offset of every field of those records;
- per architecture, using the predictions for that architecture.

The coverage is measured, not assumed. Against the Windows SDK 10.0.26100.0
the check covers about 21% of the architecture-level facts, with zero
mismatches. The rest are records the SDK headers do not declare under the
names the metadata uses: internal metadata types, projection types with no C
counterpart, and records behind feature gates the check does not enable. The
report states the covered count, so a drop is visible.

Two outcomes stay apart, because conflating them would let a check that
proves nothing look like a check that passes:

- **a failed static assertion** is an ABI defect: the SDK disagrees with the
  generated layout, and the run fails;
- **a type the headers do not declare** is a coverage gap: the binding may
  still be correct, but nothing here proves it.

The report states the two counts separately:
`zig-out/reports/abi-exhaustive.json` records `coveredTypeFacts`,
`coveragePercent`, `gapTypeFacts`, `mismatches` and `gapReasons`. A
`MinCoveragePercent` floor stops the check from quietly degrading into
nothing.

Records that differ for a reason the generator cannot fix are listed in
`test/abi-known-divergences.json`, each with its reason — a version-gated SDK
declaration, a flexible array member, a metadata projection difference, or a
name that is not a type at all. An entry there is a decision, not a way to
make a failure disappear: a fact that stops matching the list fails the
check.

## 5. What the curated oracle covers

**The curated ABI evidence is a high-risk sample, not an exhaustive proof.** A
passing `tools/Test-Abi.ps1` run does **not** mean every generated declaration
is ABI-correct.

What the oracle actually covers:

- core struct sizes and alignments, and field offsets;
- the `VARIANT`, `DECIMAL`, and `CY` union layouts, including synthetic C structures
  that reproduce the extent of anonymous nested unions (no nonexistent C typedef is
  assumed);
- packing boundaries at pack 1, 2, and 4;
- architecture-selected records;
- SIMD alignment, with the audited overrides described above;
- exported function signatures, including COM interface parameters, which must be
  projected as optional pointers;
- **calling conventions**. The oracle compares the convention the generated
  binding uses against the convention the SDK declaration requires, and proves that
  the SDK's own macro (`WINAPI`, `CDECL`) denotes the same type as the literal
  declaration. Comparing pointer sizes alone would prove nothing: every calling
  convention has the same size as `void *`. On x86 the conventions differ in how
  they pass arguments and clean the stack, so a mismatch is a real ABI defect
  that this check now catches.

In addition, the generator emits every layout fact it predicts as a comptime
assertion inside the generated tree. A wrong prediction therefore becomes a
compile-time failure in the generated package rather than a silent ABI bug, and it
is caught by the all-namespace compile check.

What the curated oracle does **not** cover:

- the full set of Win32 types and functions — the sample is deliberately high-risk and
  small;
- every metadata `ClassLayout` disagreement. Where the metadata packing value and the
  SDK C layout disagree (for example `IPV6_ADDRESS_EX`), the affected facts are
  excluded from the C oracle and reported as gaps, rather than forcing one side to
  "pass";
- ARM64 variants of records that the pinned metadata does not declare (section 2).

The report states this explicitly: `scope` is `curated high-risk sample; not
exhaustive`, and `uncovered` is a first-class field of the JSON report rather than a
footnote.

## 6. What neither oracle covers

- **Function signatures whose parameter types the headers spell differently.**
  The signature check compares every exported function's parameter types with
  the SDK's own prototypes, on the size and the alignment of each parameter,
  and the compiler confirms that none of the 18,372 functions differs. What
  it cannot compare is a function the header set does not declare: about
  12,000 of them are in a library the public headers do not describe.
- **Records the SDK headers do not declare.** A binding for such a record is
  not wrong, but no header proves it right.
- **Macros.** A C macro has no metadata representation, so no oracle can
  compare one. The hand-written `runtime/macros.zig` provides the common
  ones with the SDK's own semantics.
- **ARM64 variants of records that the pinned metadata does not declare**
  (section 2).

## 7. How to check compatibility yourself

```powershell
# ABI cross-check with the default (Zig-bundled headers) oracle
pwsh -NoProfile -File tools/Test-Abi.ps1 -BindingsDir zig-out/package

# ABI cross-check against a real Windows SDK include tree
pwsh -NoProfile -File tools/Test-Abi.ps1 -BindingsDir zig-out/package `
  -SdkIncludeDir 'C:\Program Files (x86)\Windows Kits\10\Include\<sdk-version>'

# Restrict the check to specific targets
pwsh -NoProfile -File tools/Test-Abi.ps1 -BindingsDir zig-out/package `
  -Targets x86_64-windows-gnu

# The exhaustive oracle: every record against the SDK headers
pwsh -NoProfile -File tools/Test-AbiExhaustive.ps1 `
  -ManifestPath zig-out/reports/abi-manifest.json `
  -SdkIncludeDir 'C:\Program Files (x86)\Windows Kits\10\Include\<sdk-version>'

# The signature oracle: every function's parameter types against the SDK
pwsh -NoProfile -File tools/Test-AbiSignatures.ps1 `
  -ManifestPath zig-out/reports/abi-manifest.json `
  -SdkIncludeDir 'C:\Program Files (x86)\Windows Kits\10\Include\<sdk-version>'
```

The default target list is `x86-windows-gnu`, `x86_64-windows-gnu`,
`aarch64-windows-gnu`, or whatever the `WIN32ZIG_TARGETS` environment variable lists.
