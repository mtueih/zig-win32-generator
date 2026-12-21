<div align="right">

**English** | [简体中文](README.zh-CN.md)

</div>

# zig-win32-generator

Generate reproducible, cross-architecture Zig bindings for the Win32 API from a pinned [`win32metadata`](https://github.com/microsoft/win32metadata) release. The generator keeps declaration fidelity and verifies ABI facts instead of claiming an automatically proven "full Win32" surface.

This repository maintains the generator, pipeline, and a small hand-written runtime. Pre-generated binding snapshots are distributed by [`zig-win32`](https://github.com/mtueih/zig-win32). The output is a low-level projection: Win32 namespaces, types, calling conventions, and explicit layout are preserved; no high-level abstraction is added.

## 1. Architecture

```text
Pinned win32metadata nupkg (version + SHA-256)
               │
     download, cache, SHA-256 verify
               ▼
        extract all WinMD files
               ▼
   WinmdExporter: WinMD → JSON Lines IR v2
               ▼
     Zig generator: IR → Zig library tree
               ▼
   packager: add build.zig / build.zig.zon / LICENSE
               ▼
   compile, ABI cross-check, runtime smoke tests
```

A **library** is a tree containing only `src`; a **package** is that library plus Zig build files and the license.

| Module | Responsibility |
| --- | --- |
| `src/main.zig` | CLI, IR load, lowering, diagnostics, output. |
| `src/layout.zig` | Layout model: size, alignment and field offset predictions shared by the emitter and the self-verification pass. |
| `src/naming.zig` | Identifier escaping and namespace-path conversion. |
| `src/ir.zig` | Strict loader for manifest/records/types/signatures/attributes; accepts legacy v1 and v2 IR. |
| `src/lower.zig` | Type database: nesting, constants, COM bases, layout, architecture masks. |
| `src/zigtype.zig` | Metadata type → Zig type rendering (COM interfaces are optional pointers). |
| `src/overrides.zig` | Native projections, calling conventions, audited layout overrides. |
| `src/emit.zig` | Emits declarations, reports, and ABI-aware API inventory. |
| `src/oom.zig` | The single out-of-memory exit path. |
| `runtime/zig.zig` | Hand-written helpers: `HRESULT`, `COLORREF`, strict GUID parsing. |
| `runtime/macros.zig` | Hand-written built-ins the metadata cannot express: `SUCCEEDED`, `MAKEINTRESOURCE`, `FIELD_OFFSET`, and the rest of the SDK's macro vocabulary. |

`exporter/WinmdExporter` writes IR v2 (`manifest.json` + `records.jsonl`). v2 adds `schemaVersion`/`formatVersion`, full named identity for custom modifiers, and `systemType`; v1 is accepted for compatibility with strict shape checks. See [exporter/README.md](exporter/README.md) for the schema.

The generated package exposes two hand-written modules next to the generated
tree: `win32.zig` (types and GUID parsing) and `win32.macros` (the SDK's macro
vocabulary). A C macro has no metadata representation at all, so no generator
can produce one; providing them means a caller does not have to re-derive
`SUCCEEDED` or `MAKEINTRESOURCE` at every use site.

`examples/` holds a small consumer that imports the package by name, the way
a dependent project does. It is built by the verification suite, so the
package's public shape is checked, not only its internals:

```powershell
zig build --build-file examples/build.zig example
```

## 2. Requirements

- Windows; PowerShell 7.
- Exact Zig version in [lock.json](lock.json).
- Exact .NET 10 SDK version in [lock.json](lock.json) (`dotnet_sdk_version`).
- Python 3 for the IR schema check (`tools/tests/Test-IrSchema.ps1`). In CI it is
  provided by a pinned `actions/setup-python` step; locally set `WIN32ZIG_PYTHON` to
  the interpreter to use.
- Network access for the first metadata download or update checks.

## 3. Source workflow

```powershell
# Full pipeline: download → export → generate → package
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1

# Generate from an existing IR (no download/export)
zig build run -- --ir zig-out/ir --out zig-out/library \
  --api-report zig-out/reports/api.json \
  --generation-report zig-out/reports/generation.json

# Inspect a type without generating
zig build run -- --ir zig-out/ir --find FILE_INFO_BY_HANDLE_CLASS

# Standalone exporter self-tests
dotnet run --project exporter/WinmdExporter -c Release -- --self-test

# Standalone exporter
dotnet run --project exporter/WinmdExporter -c Release -- \
  --manifest zig-out/winmd/assemblies.json --out zig-out/ir
```

The `win32zig` executable has a single generation interface (there are no `generate`/`gen`/`package`/`check-update` subcommands):

| Argument | Purpose |
| --- | --- |
| `--ir <dir>` | Required. IR directory containing `manifest.json` and `records.jsonl`. |
| `--out <dir>` | Required unless `--find` is used. Library root; writes `src/**`. |
| `--api-report <path>` | Optional ABI-aware API inventory JSON. |
| `--generation-report <path>` | Optional generation statistics and diagnostics JSON. |
| `--find <name>` | Print matching TypeDef diagnostics and exit without writing files. |

Packaging is a separate PowerShell tool:

```powershell
pwsh -NoProfile -File tools/New-ZigPackage.ps1 \
  -LibraryDir zig-out/library -OutputDir zig-out/package \
  -Name win32 -Version 0.1.0 \
  -Fingerprint 0xb50ba1d100000001
```

It copies `src`, adds `build.zig`/`build.zig.zon`/`win32-manifest.json`, and includes the repository `LICENSE` and `THIRD-PARTY-NOTICES.md`. The manifest records the binding version, metadata version and Zig version triple, so a downstream consumer can tell exactly what produced the package. The package build files are Win32-agnostic.

The package carries two Zig versions with different jobs. The **anchor** (`zig_version` in `lock.json`, recorded as `zigVersion` in `win32-manifest.json`) is the exact compiler the bindings were generated and verified with; it advances with every verified upgrade and is provenance, not a build constraint. The **floor** (`package_minimum_zig_version` in `lock.json`, written to `minimum_zig_version` in the package's `build.zig.zon`) is the oldest compiler the generated sources are known to parse. The package's `build.zig` refuses only compilers older than the floor and prints a note when the building compiler differs from the anchor, because the comptime layout assertions re-verify the ABI on whichever compiler builds the tree.

A compatible upgrade moves the anchor and leaves the floor unchanged. Raise the floor explicitly with `-PackageMinimumZigVersion` only when a Zig release changes what the generated sources can parse. `-MinimumZigVersion` on `New-ZigPackage.ps1` is a local override; the pipeline passes the locked floor. To trial a compiler upgrade, install/select the desired Zig and run `pwsh -NoProfile -File tools/Update-ZigPin.ps1 -ZigVersion <version>`; the helper preserves the floor by default and rolls back the pin if unit or quick verification fails.

### Failure behaviour

The generator never leaves a half-written tree behind. It renders into a staging
directory next to the output and swaps it in with a single rename once every file
is written and every diagnostic is known. A failed or interrupted run therefore
leaves the previous output exactly as it was, instead of a tree that mixes the old
generation with a partial new one.

The exit code says what went wrong:

| Exit code | Meaning |
| --- | --- |
| `0` | The tree was generated and the output was replaced. |
| `1` | Usage error, or the IR could not be loaded. |
| `2` | Generation ran but a named type could not be projected. The diagnostics list every affected type. |
| `3` | The output could not be written, or the destination was not usable. |

An out-of-memory condition is reported as a diagnostic with exit code `1`, not as
a panic trace.

## 4. Verification

```powershell
# Source-level unit tests of the generator itself
zig build unit

# Quick: generation, ABI cross-check, runtime smoke tests (x86_64 Windows)
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Quick

# Add all-namespace compile checks for x86, x86_64, aarch64
pwsh -NoProfile -File tools/Invoke-Tests.ps1

# Add byte-for-byte determinism comparison
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism

# Tool-level tests
pwsh -NoProfile -File tools/tests/Test-PsTools.ps1
pwsh -NoProfile -File tools/tests/Invoke-VerifyToolTests.ps1
pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1
pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
pwsh -NoProfile -File tools/tests/Test-PackageZigPin.ps1
pwsh -NoProfile -File tools/tests/Test-ZigPinUpdate.ps1
pwsh -NoProfile -File tools/tests/Test-PackedFlags.ps1
```

Equivalent Zig build steps: `zig build unit` (generator unit tests), `zig build test` (`-Quick`), `zig build check` (default), `zig build verify` (`-Determinism`).

Every one of these runs in the `verify` workflow, so a green `verify` check means
all of them passed on that commit.

`tools/Invoke-Tests.ps1` runs `zig build unit` first, so the generator's own
tests — including the IR loader's negative cases — are checked before the
pipeline generates anything. `src/unit_tests.zig` aggregates every generator
module because Zig only discovers tests through imports reachable from the root
source file.

### Layout self-verification

The generator predicts the size, alignment and field offsets of every generated record with the model in `src/layout.zig`. A prediction is only a hypothesis: **the Zig compiler decides**. Each prediction is written into a per-namespace `_layout_assertions.zig` file as a comptime assertion, and `src/root.zig` imports those files, so compiling the generated tree proves or disproves the model.

```text
src/layout.zig  ──predicts──▶  src/win32/<ns>/<ns>_layout_assertions.zig
                                          │
                                          ▼
                       Zig compiler evaluates @sizeOf / @alignOf / @offsetOf
                                          │
                        mismatch ──▶ @compileError, the build fails
```

This turns layout from a claim into a checked fact:

- Every record in the tree is covered, not a curated sample. A layout defect fails the build of the published package instead of shipping a binding whose field offsets disagree with the Windows ABI.
- The assertion files are ordinary Zig sources, so `tools/Test-AllNamespaces.ps1` compiles them for every supported target along with the rest of the tree.
- A disagreement names the record, the fact (size, alignment or offset), and both values, so the report says which model rule was wrong.

The assertions do not replace the C oracle below: they prove the generated binding matches the generator's model, while the C oracle compares that model with the Windows SDK headers.

### What the ABI oracle covers

`tools/Test-Abi.ps1` compares Zig comptime facts with Windows SDK C headers for a curated high-risk sample: core structs, VARIANT/DECIMAL/CY unions, packing boundaries, architecture-selected records, SIMD alignment, and exported function signatures (including COM interface pointers and **calling conventions**). It writes `zig-out/reports/abi.json` with per-target results, evidence, and an explicit `uncovered` list.

The calling-convention check compares the convention the generated binding uses against the convention the SDK declaration requires, and proves that the SDK's own macro (`WINAPI`, `CDECL`) denotes the same type as the literal declaration. Comparing pointer *sizes* would prove nothing: every convention has the same size as `void *`. On x86 the conventions differ in how they pass arguments and clean the stack, so a mismatch there is a real ABI defect.

**Scope limits (honest by design):**

- The sample is not exhaustive. A passing run does not prove every generated declaration is ABI-correct. The layout assertions above cover the generated tree in full, but they compare the generator against the Zig compiler, not against the SDK headers.
- SIMD alignment facts absent from metadata (`M128A`, `ARM64_NT_NEON128`) use a closed, audited override; the report marks evidence dynamically. `ARM64_NT_CONTEXT` is only emitted for x86/x64 because that is what the pinned metadata declares; aarch64 coverage is reported as a metadata gap, not invented.
- Some metadata `ClassLayout` packing values disagree with SDK C layout (for example `IPV6_ADDRESS_EX`); affected facts are excluded from the C oracle and reported as gaps rather than silently forcing either side.
- Anonymous nested unions are checked via the parent extent and synthetic equivalent C structures; no nonexistent C typedef is assumed.
- COM arrays use capacity checks in the runtime test, but the generator still emits raw ABI signatures; ergonomic wrappers are not generated.

## 5. Pins and update policy

`lock.json` pins the binding version, the Zig version, the .NET SDK version, the metadata version, and the nupkg SHA-256. The scheduled update workflows only **propose** candidates: they create a commit/PR with the candidate SHA, verification result, and review signal. They never merge. The metadata API diff (`tools/Compare-Win32Api.ps1`) validates schema-v2 reports with per-architecture variants and ABI details; unknown schemas, missing details, layout/calling-convention/constant/architecture changes require manual review. `safeAdditive` is advisory, not merge authorization.

Repository administrators must configure branch protection, the required `verify` check, and human approval on the candidate head; see [.github/CI-GOVERNANCE.md](.github/CI-GOVERNANCE.md). External actions are pinned to full commit SHAs and updated by Dependabot.

## 6. Releasing

The release procedure — the exact steps, the tag format, the branch-protection
configuration an administrator has to apply, and what must not be claimed before a
tag exists — is written down in [.github/RELEASE.md](.github/RELEASE.md). It is a
manual runbook on purpose: a single-maintainer project does not need an automated
release workflow, and a runbook cannot silently grant itself write permissions.

## 7. License

ISC. See [LICENSE](LICENSE). Generated packages include this license and the [third-party notices](THIRD-PARTY-NOTICES.md) for the upstream metadata they are derived from.

This project is a community project. It is not affiliated with, endorsed by, or
supported by Microsoft. Win32, Windows, and the metadata it derives from are
trademarks of Microsoft Corporation. The generated bindings are a mechanical
projection of publicly published metadata; no Microsoft source code is
included, and the generated output has not been reviewed by Microsoft.
