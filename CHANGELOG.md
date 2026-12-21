# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Work that is present in the working tree but is not part of a published binding
version yet.

### Added

- Packed `[Flags]` projections now expose `toInt`, `fromInt`, `unionWith` and
  `contains`, so callers can combine metadata flag sets and pass their exact
  integer ABI representation without reimplementing bit operations. The
  Windows runtime smoke test exercises conversion, union and containment.
- `tools/Update-ZigPin.ps1` provides a controlled compiler-pin upgrade path:
  it requires the requested compiler to be selected, runs unit and quick
  verification, and restores `lock.json` byte-for-byte if checks fail. It
  preserves the package floor by default; `-PackageMinimumZigVersion` is
  the explicit override when syntax compatibility changes.
- `package_minimum_zig_version` in `lock.json` (currently `0.17.0`):
  the compatibility floor for the generated package, separate from the exact
  `zig_version` anchor, so a compatible compiler upgrade moves the anchor
  without raising the floor.
- CI runs Zig and .NET formatting checks, and the Zig-pin helper has dry-run
  and rollback tests.
- ABI test compiler caches created as top-level `h/` and `tmp/` directories
  are ignored so a verification run does not dirty the repository.

- `binding_version` in `lock.json` (currently `0.1.0`), so the binding version has a
  single source of truth next to the Zig and metadata pins. The package assembler
  rejects a `-Version` that does not match it.
- `dotnet_sdk_version` in `lock.json` (currently `10.0.405`), so the .NET SDK that
  builds the exporter is pinned exactly like every other toolchain input. The
  `verify` workflow uses the pinned value instead of a floating `10.0.x`.
- `win32-manifest.json` in the generated package, recording `bindingVersion`,
  `metadataVersion`, `zigVersion`, `nupkgSha256`, `irSchemaVersion`, and the
  provenance fields `generatorCommit`, `irManifestSha256` and `irRecordsSha256`.
- `tools/Test-PackageHygiene.ps1`, which asserts the exact set of package root
  entries, rejects build/test residue (cache directories, executables, PDBs, reparse
  points), and validates the manifest fields.
- `tools/tests/Test-PackageZigPin.ps1`, which fails unless the generated
  package's `.minimum_zig_version` equals the locked package floor, the floor
  does not exceed the locked anchor, and `win32-manifest.json` records the
  anchor.
- `.github/CI-GOVERNANCE.md`, documenting that branch protection, the required
  `verify` check, and human approval are configured by a repository administrator and
  are not created by a workflow file.
- `.github/RELEASE.md`, a manual release runbook: the exact steps to cut a release,
  the branch-protection configuration an administrator must apply, and a plain
  statement that no tag and no GitHub release exist yet.
- `.github/dependabot.yml`, proposing weekly GitHub Actions updates.
- `tools/tests/Test-CiGovernance.ps1`, a static policy check over the workflows,
  the update jobs, and the governance document. It now also asserts that the IR
  schema test and the package Zig-pin check stay wired into the `verify` workflow.
- `schema/ir-v2.schema.json` plus `schema/README.md`: a standalone JSON Schema
  (draft 2020-12) contract for the IR v2 directory, with golden fixtures in
  `test/ir-fixtures/` and a validator driven by `tools/tests/Test-IrSchema.ps1`.
  The schema test now runs in `verify` with a pinned Python interpreter, so the
  contract cannot rot unnoticed.
- `src/layout.zig`: the layout model that predicts record size, alignment, and field
  offsets. Every predicted fact is also emitted as a comptime assertion in the
  generated tree, so a wrong prediction fails at compile time instead of silently
  producing a binding with the wrong ABI.
- `src/oom.zig`: the single out-of-memory exit path. Allocation failures are
  reported as a diagnostic instead of a panic trace.
- Table-driven negative tests for the IR loader: ranges that leave the addressed
  table, ranges whose start plus count overflows, a non-empty range that starts at
  zero, an unknown signature kind, an out-of-range char code, and a handle that
  points past the declared rows.
- `zig build unit`, a build step that runs the generator's own source-level Zig
  unit tests. `src/unit_tests.zig` aggregates every generator module so that
  Zig's test discovery reaches the tests in all of them; the runtime has its own
  root module because Zig does not allow `../` imports outside a module's source
  directory. Every verification tier now runs these tests first, through
  `tools/Invoke-Tests.ps1`.
- A depth limit for IR value nodes. A value can nest as deeply as a type,
  because `enum`, `boxed` and `array` values each hold another value, and the
  value parser had no limit where the type and method-signature parsers had
  one. A corrupt or hostile IR file therefore exhausted the stack instead of
  being rejected. The limit is shared by the strict parser, the unchecked
  parser, and the attribute flattening walk, and a regression test pins it.
- `runtime/macros.zig`, a hand-written module with the Win32 built-ins that
  the metadata cannot express, because a C macro has no metadata
  representation at all: `SUCCEEDED`, `FAILED`, `HRESULT_FROM_WIN32`,
  `WIN32_FROM_HRESULT`, `MAKEINTRESOURCE`, `FIELD_OFFSET`, `SIZEOF`,
  `LOWORD`, `HIWORD`, `LOBYTE`, `HIBYTE`, `SWORD`, the `S_OK` / `S_FALSE` /
  `E_FAIL` family, and `INVALID_HANDLE_VALUE`. The spellings and semantics
  follow the SDK headers exactly, and the module is reachable from the
  package root as `win32.macros`.
- An exhaustive ABI oracle. The generator writes an ABI manifest that states
  the predicted size, alignment and field offset of every record on every
  architecture, and `tools/Test-AbiExhaustive.ps1` compiles each fact as a C
  `_Static_assert` against the SDK headers. A failed static assertion is an
  ABI defect; a type the headers do not declare is a coverage gap, and the
  report states the two counts separately, so a check that proves nothing
  cannot look like a check that passes.
- `test/abi-known-divergences.json`, the record of the differences the
  generator cannot fix, each with its reason, and
  `tools/Update-AbiDivergences.cjs`, which regenerates it from the report
  without inventing a reason for a fact it cannot classify.

### Fixed

- **Three records had the wrong alignment.** `SLIST_ENTRY`, `SLIST_HEADER` and
  `MEMORY_BASIC_INFORMATION64` are `DECLSPEC_ALIGN(16)` in the SDK, and the
  metadata carries no alignment for them, so the generated bindings had
  alignment 8. An SLIST entry must be 16-byte aligned on Win64, which is why
  the SDK declares a separate type for it instead of reusing
  `SINGLE_LIST_ENTRY`. The audited alignment list now covers every record the
  SDK declares with an explicit alignment.

- **The layout walk guessed past its depth limit.** The comment above the
  limit promised that the caller records a failure, and nothing did: the walk
  returned the pointer size, and the guess was then written into the generated
  tree as a comptime assertion, which only proves that the generator agrees
  with itself. The limit is not theoretical — the deepest record in the pinned
  metadata nests 36 levels against a limit of 40. The walk now records a
  failure, so generation fails rather than emitting a plausible-looking
  declaration.

- **Identifiers and field names were not escaped.** A quoted identifier is a
  string literal, and a field name in an `@offsetOf` assertion is a string
  literal too. The metadata loader does not restrict identifier bytes, so a
  name containing a quote or a backslash produced a generated file that does
  not compile. Both are now escaped the way a string literal is.

- **Constant name collisions dropped declarations.** A constant whose name was
  already taken was counted and skipped, which silently removed it from the
  binding, and the collision was never explained. The constant is now
  renamed, the rename is reported, and the constant stays reachable.

- **The exporter's `System.Type` identity was too loose.** A `TypeRef` named
  `System.Type` was treated as the real `System.Type` when its namespace and
  name matched and its scope was an assembly reference, so any assembly could
  declare a type with that name and have it projected as `System.Type`. The
  scope now has to resolve to an audited core-library identity, compared with
  the shared identity matcher rather than a second set of rules.

- **The exporter's preflight traversals lost their error context.** The
  traversals that walk a row's child ranges ran outside the per-record error
  wrapper, so a raw metadata exception was reported as "internal error"
  without the table and RID the other failures carry. They now go through the
  same row wrapper, and an allocation failure is never swallowed.

- **The exporter's self-test reported "skipped" and passed anyway.** The
  byte-level determinism check over the full export needs the real manifest,
  and without it the job went green without ever having exercised the real
  input. The self-test now takes the manifest path explicitly, says whether it
  ran, and fails when the named manifest does not exist.

### Changed

- **Generation is now atomic.** The generator renders into a staging directory next
  to the output and swaps it in with a single rename once every file is written and
  every diagnostic is known. A failed or interrupted run leaves the previous output
  exactly as it was, instead of a tree that mixes the old generation with a partial
  new one.
- The IR loader reports an allocation failure as `error.OutOfMemory` instead of
  `error.InvalidIr`. A caller that saw "invalid IR" could not tell a corrupt
  input file from a machine that ran out of memory, and the two need different
  responses.
- The dependency-update workflows install the .NET SDK version from
  `lock.json` instead of a floating `10.0.x`, so a candidate metadata upgrade
  is verified against the compiler the project claims to pin.
- The artifact uploads keep the 80 MB API inventory for fourteen days instead
  of for the repository default.
- The security policy no longer suggests opening an issue "visible only to
  maintainers" as a fallback, because no repository setting provides that.
- Both READMEs state that this is a community project with no relationship to
  Microsoft, so the package name cannot be read as an official one.
- The ABI oracle finds the installed Windows SDK by itself, because the
  GNU-compatible headers bundled with Zig declare far fewer types than the
  real SDK does. Its header set was widened to the headers that carry the
  records `windows.h` does not pull in, which raises the measured coverage of
  the architecture-level facts from 16.2% to 21.5%.
- The ABI oracle splits a header list on commas. PowerShell passes
  `-Header a.h,b.h` as a single string when a script is run with `-File`, so a
  caller that passed several headers got one header with a comma in its name
  and the check covered far less than it appeared to.
- An exhaustive signature check. The generator writes every exported
  function's signature into the ABI manifest, with the SDK's own spelling of
  each parameter type, and `tools/Test-AbiSignatures.ps1` compares the two on
  the properties the ABI depends on: the size and the alignment of every
  parameter. The exact C type is stricter than that — `LONG` and `int` are the
  same 32-bit signed integer, `PSTR` and `LPCSTR` differ only in constness,
  and a flag enumeration and a plain `DWORD` have the same size and alignment —
  so the tool asks the compiler about both spellings and compares the answers.
  Out of 18,372 functions and 2,204 distinct spelling differences, the
  compiler confirms none that changes a size or an alignment.
- **The IR loader no longer keeps process-wide state.** The loaded bundle, the
  allocator and the validation arena used to live in module-level variables, which
  made the loader single-shot and made a second load reinterpret the first bundle's
  records. The context is now passed explicitly, and a test pins that two loaded
  bundles stay independent.
- **The IR loader validates row ranges.** A range is rejected when it leaves the
  addressed table, when `start + count` overflows, or when a non-empty range starts
  at zero. Before, a corrupt range silently read rows of another table.
- **The failure kinds are distinct.** Exit code `2` means a named type could not be
  projected, exit code `3` means the output could not be written, and exit code `1`
  covers usage errors, an unloadable IR and an out-of-memory condition.
- The package assembler now writes `win32-manifest.json` next to `build.zig`,
  `build.zig.zon`, and the copied `LICENSE`, and takes the metadata fields for that
  manifest from `lock.json`. It rejects a `-Version` that does not match
  `binding_version`, and it retries the directory rename that replaces an existing
  output instead of failing on a transient scanner lock.
- The generated package now enforces a **compatibility floor** instead of an
  exact Zig version. Its `build.zig` refuses only compilers older than
  `package_minimum_zig_version` from `lock.json`, notes when the building
  compiler differs from the recorded anchor, and relies on the comptime layout
  assertions to re-verify the ABI; the anchor stays in `win32-manifest.json`
  as provenance and keeps moving with every verified compiler upgrade, while
  content differences come from the metadata pin and syntax differences from
  the Zig pin.
- The exporter now resolves every assembly-identity comparison through one matcher
  (`AssemblyIdentityMatcher`), so the simple-name, culture, public-key-token and
  version rules are stated once instead of being spelled out per call site.
- The exporter now confines manifest inputs to the manifest's own directory: a
  relative path that escapes it, a UNC path, a drive or alternate-data-stream
  colon, a trailing dot or space, and the reserved DOS device names are rejected.
- The package assembler now copies `THIRD-PARTY-NOTICES.md` into the package, and
  the hygiene check expects it. `THIRD-PARTY-NOTICES.md` no longer claims the copy
  step is outstanding.
- The verification suite runs the ABI cross-check and the runtime smoke test against a
  copied package under `zig-out/_verify`, so the packaged tree is never mutated by the
  checks.
- `-Determinism` now compares the regenerated **package** as well as the regenerated
  library, file by file.
- Workflows pin every external action to a full commit SHA with the reviewed release
  tag in a comment, keep the default permission set at `contents: read`, and give the
  update jobs only `contents: write`, `issues: write`, and `pull-requests: write`.
- The `verify` job now has the stable job name `verify`, runs on pushes to `main`,
  and does not cancel an in-flight `pull_request` run.
- `LICENSE` names "zig-win32-generator contributors" as the copyright holder.

### Fixed

- **The generator's own Zig unit tests were never executed.** The 21 test
  blocks in `src/` and `runtime/` ran only when a developer typed
  `zig test src/main.zig` by hand, and that command discovered *zero* tests,
  because Zig only finds tests through imports reachable from the root file.
  The `verify` workflow therefore never checked the IR loader's negative
  cases. They now run in `zig build unit`, which every verification tier and
  CI execute.
- **The exporter's real-metadata integration test was silently skipped in CI.**
  `WinmdExporter --self-test` includes a byte-level determinism check over the
  full 940,908-record export, but it requires `zig-out/winmd/assemblies.json`,
  which the verification pipeline generates. Every workflow ran the self-test
  *before* that pipeline, so the test reported "skipped" and passed. The
  self-test now runs after the pipeline in `verify` and in both update
  workflows, and the CI governance check asserts that ordering.
- **The dependency-update workflows ignored the pinned .NET SDK.** Both used a
  floating `10.0.x` while `lock.json` pins `10.0.405` and the `verify` workflow
  uses the pinned value, so a candidate metadata upgrade could be verified
  against a different compiler than the project claims to pin. Both now
  install the locked version, and the governance check rejects a floating one.
- `AttrValue.asInt` no longer panics on a `uint` attribute above
  `maxInt(i64)`; the value is truncated to its bit pattern instead.

- **The calling convention of exported functions was read from the wrong bits.**
  `ImplMap.attributes` is a `MethodImportAttributes` value whose calling
  convention lives in bits 8..10. The generator read the low bits instead,
  which hold `ExactSpelling` and the character set, so **every** exported
  function was labelled cdecl. On x86 that is a real ABI defect: cdecl and
  stdcall pass arguments differently and clean the stack differently. The
  generated tree now uses the convention the metadata actually declares
  (15,412 of 15,784 exported functions changed from `.c` to the correct
  convention).
- **The ABI oracle now compares calling conventions instead of only pointer
  size.** `sizeof(fnptr) == sizeof(void*)` holds for every convention, so it
  proved nothing about the convention itself. The oracle now compares the
  convention the generated binding uses against the convention the SDK
  declaration requires, and proves that the SDK's own macro (`WINAPI`,
  `CDECL`) denotes the same type as the literal declaration. A deliberately
  wrong convention in the generated tree is now caught on x86.
- `test/abi_dump.zig` no longer shadows the `F` helper with a local alias, which
  Zig's AST check reports as `local constant shadows declaration of 'F'`.
- `tools/Invoke-Tests.ps1` no longer fails in its cleanup block. The condition
  `Test-Path ... -PathType Container -and <count>` made PowerShell read `and`
  as a parameter name, so the script reported a parameter error after every
  successful run instead of reporting success.
- Nested output directories are now created recursively instead of failing on a
  missing parent directory.

### Removed

- `README_zh.md`; the Simplified Chinese README is now `README.zh-CN.md`.
- The generator's own WinMD reader: all metadata now reaches the generator through
  the exporter and the strict IR loader, and `src/md.zig` is a compatibility facade
  over the IR model.

## [0.1.0] - 2026-12-18

Initial generator release. This is the first version of the repository as a
standalone generator; generated snapshots are distributed separately by
[`zig-win32`](https://github.com/mtueih/zig-win32).

> **Publication status.** This version is recorded in `lock.json` as
> `binding_version` and in this changelog, but the repository has **no Git tag
> and no GitHub release for it yet**. Until a tag exists, treat `0.1.0` as the
> version the current tree produces, not as a published artifact. The release
> procedure is in [.github/RELEASE.md](.github/RELEASE.md).

### Added

- Initial `win32zig` generator that turns a pinned `win32metadata` release into a Zig
  library tree of Win32 declarations, preserving namespaces, types, calling
  conventions, and explicit layout.
- Merge of the Direct3D12 metadata into the same package, so that
  `Microsoft.Direct3D.D3D12.winmd` and `Windows.Win32.winmd` are exported together,
  together with compile checks for all Windows architectures (x86, x86_64, aarch64).
- A strict IR export through `System.Reflection.Metadata` into a deterministic JSON
  Lines IR (`manifest.json` + `records.jsonl`). Before that, the third-party WinMD
  parser was replaced by an in-house metadata reader inside the generator; that
  reader was later removed as well, so that all metadata now reaches the generator
  through the exporter and the strict IR loader.
- A pinned-metadata release tool that downloads
  `Microsoft.Windows.SDK.Win32Metadata.<version>.nupkg` and verifies its SHA-256.
- GitHub Actions workflows: a `verify` workflow that runs the exporter self-tests,
  the PowerShell tool tests, and the full pipeline/determinism/namespace/ABI/runtime
  verification, plus scheduled `zig update` and `win32metadata update` workflows that
  only *propose* candidate pins and never merge.
- Verification tooling ported to PowerShell: the ABI cross-check against Windows SDK
  C headers, the all-namespace compile check, and the Windows x86_64 runtime smoke
  test.
- Bilingual English and Simplified Chinese READMEs.

### Changed

- The generator's verification was decoupled from the distribution repository: this
  repository verifies its own output and no longer depends on another repository.
- The pipeline was split into a pinned-input stage and a package stage, so the
  metadata acquisition and the packaging can be run, tested, and reasoned about
  separately.
- All pins (Zig version, metadata version, nupkg SHA-256) were unified in
  `lock.json` and shared with CI through a common `read-lock` composite action.
- The project was renamed to a Zig-first name (`zig-win32-generator`), and the
  generated package name was aligned accordingly.

### Fixed

- Nested output directories are now created recursively instead of failing on a
  missing parent directory.

### Documentation

- Documented metadata fidelity, the latest-Zig update policy, the self-contained
  metadata parsing, and the win32metadata release tool.
- Documented the CI workflow template and its workflow-scope requirement.

### Licensing

- The project is licensed under the ISC license (see [`LICENSE`](LICENSE)); generated
  packages include that license.
