# Contributing to zig-win32-generator

Thanks for helping improve the Win32 metadata → Zig generator.

This repository contains **only the generator**: the Zig generator, the .NET metadata
exporter, the PowerShell pipeline, the verification tooling, and a small hand-written
runtime. Generated binding snapshots are **not** committed here; they are distributed by
[`zig-win32`](https://github.com/mtueih/zig-win32).

## 1. Requirements

| Requirement | Version |
| --- | --- |
| Operating system | Windows |
| Shell | PowerShell 7 (`pwsh`) |
| Zig | exactly the version pinned in [`lock.json`](lock.json) — currently `0.17.1` |
| .NET | .NET 10 SDK (the exporter targets `net10.0`) |

`tools/Invoke-Win32Pipeline.ps1` probes `DOTNET_ROOT`, `PATH`, and the usual install
locations for a .NET 10 SDK and fails with a clear error when none is found. Network
access is needed for the first metadata download; afterwards the verified nupkg is
cached under `.cache/win32metadata`.

`build.zig` refuses to build with any Zig other than the pinned version, because the
exact compiler version is what keeps the generated output byte-for-byte reproducible.
The generated package carries a separate compatibility floor,
`package_minimum_zig_version` in `lock.json`: compatible upgrades move only
the anchor, while the floor changes explicitly when syntax compatibility changes.

## 2. Repository layout

| Path | Contents |
| --- | --- |
| `src/` | The Zig generator (`main.zig`, `ir.zig`, `lower.zig`, `layout.zig`, `zigtype.zig`, `overrides.zig`, `emit.zig`, `md.zig`, `naming.zig`). |
| `exporter/` | The .NET 10 `WinmdExporter` console tool and the IR schema documentation in `exporter/README.md`. |
| `schema/` | The standalone JSON Schema (draft 2020-12) contract for the IR v2 directory, with its own notes in `schema/README.md`. |
| `tools/` | PowerShell pipeline, packaging, and verification scripts. |
| `tools/tests/` | Tool-level tests for the PowerShell scripts. |
| `runtime/` | Hand-written runtime helpers (`HRESULT`, `COLORREF`, strict GUID parsing) copied into the generated package. |
| `packaging/` | Templates for the generated package's `build.zig` and `build.zig.zon`. |
| `test/` | ABI fact list (`abi_dump.zig`), the Windows x86_64 runtime smoke test, and the IR schema fixtures. |
| `.github/` | Workflows, the shared `read-lock` composite action, and CI governance notes. |

## 3. Development workflow

Run everything from the repository root.

### Full pipeline (download → export → generate → package)

```powershell
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
```

This verifies the pinned nupkg's SHA-256, extracts every `.winmd` entry, runs the
exporter, runs the generator, and assembles the package in `zig-out/`.

### Generate from an existing IR (no download, no export)

```powershell
zig build run -- --ir zig-out/ir --out zig-out/library \
  --api-report zig-out/reports/api.json \
  --generation-report zig-out/reports/generation.json
```

### Inspect a type without generating anything

```powershell
zig build run -- --ir zig-out/ir --find FILE_INFO_BY_HANDLE_CLASS
```

### Exporter self-tests

```powershell
dotnet run --project exporter/WinmdExporter -c Release -- --self-test
```

### Verification

The generator's own source-level unit tests run first, in every tier:

```powershell
zig build unit
```

They live next to the code they cover. `src/unit_tests.zig` references every
generator module, because Zig discovers tests only through imports that are
reachable from the root source file — a test in an unimported module is
invisible to `zig test`. The runtime has its own root module for the same
reason. **A new test belongs in the module it covers, not in a separate
file**, and `zig build unit` must stay wired into the verification suite.

`tools/Invoke-Tests.ps1` has three levels:

| Command | What it runs |
| --- | --- |
| `pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Quick` | Generation, package hygiene, ABI cross-check, and the runtime smoke test. Skips the all-namespace compile check. |
| `pwsh -NoProfile -File tools/Invoke-Tests.ps1` | The above **plus** the all-namespace compile check for x86, x86_64, and aarch64. |
| `pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism` | The above **plus** a second library and package tree generated from the same IR and compared file by file. |

Equivalent Zig build steps: `zig build unit` (generator unit tests),
`zig build test` (`-Quick`), `zig build check` (default),
`zig build verify` (`-Determinism`).

### Tool-level tests

```powershell
pwsh -NoProfile -File tools/tests/Test-PsTools.ps1
pwsh -NoProfile -File tools/tests/Invoke-VerifyToolTests.ps1
pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1
pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
pwsh -NoProfile -File tools/tests/Test-ZigPinUpdate.ps1
```

These exercise the downloader, the nupkg expander, the package assembler, the API
comparison, the metadata release checker, the static CI-policy assertions, and the
IR schema contract against the golden fixtures in `test/ir-fixtures/`.

## 4. Commit conventions

This repository follows [Conventional Commits](https://www.conventionalcommits.org/).
The prefixes used in the existing history are:

| Prefix | Use for |
| --- | --- |
| `feat` | New user-visible capability |
| `fix` | Bug fixes |
| `refactor` | Behaviour-preserving restructuring |
| `docs` | Documentation only |
| `ci` | Workflows and CI policy |
| `test` | Tests and test tooling |
| `chore` | Maintenance that changes nothing observable |

Write the subject in the imperative mood, in lowercase, with no trailing period:

```text
fix: create nested output directories recursively
```

Keep the subject focused. Explain the *why* in the body when the reason is not obvious
from the diff. Reference issue numbers in the body, not the subject.

## 5. Branches and pull requests

- Branch from `main` and use a descriptive branch name (for example
  `fix/abi-struct-layout`).
- Open a pull request against `main`. Keep it focused on one change.
- Fill in the pull request template, in particular whether the change **alters the
  emitted ABI** and **which verification commands you ran**.
- The independent `verify` check from `.github/workflows/verify.yml` must pass on the
  exact pull-request head commit. A changed head requires a new run and a new review.
- Do not commit generated output. `zig-out/`, `.cache/`, and `metadata/` are ignored.

**Branch protection is not configured by this repository.** A repository administrator
must configure branch protection (or an equivalent ruleset), the required `verify`
check, human approval, and code-owner review. See
[`.github/CI-GOVERNANCE.md`](.github/CI-GOVERNANCE.md). The update workflows only
*propose* candidates and never merge; `safeAdditive` and "generated library identical"
are review signals, not merge authorization.

## 6. Code style

### Zig generator (`src/`)

The generator targets the Zig version pinned in `lock.json` (currently `0.17.1`) and
follows the idioms of that release:

- **Arena allocation.** Long-lived strings and buffers are allocated from the
  `std.mem.Allocator` arena passed down through the call chain; there is no general
  purpose heap management to get wrong.
- **`std.Io`.** File access goes through the `std.Io` interface (`std.Io.Dir`,
  `std.Io.Threaded`), not direct filesystem calls.
- **Fail closed.** Malformed IR, an unsupported calling convention, an unresolved named
  type, or a metadata inconsistency is an error that stops generation. There is no
  silent fallback to a plausible-looking declaration. If the metadata does not declare
  something (for example an architecture-specific context structure), the generator
  reports a gap instead of inventing one.
- Keep the module boundaries as documented in the README: `ir.zig` parses, `lower.zig`
  builds the type database, `layout.zig` predicts record layout, `zigtype.zig` renders
  types, `overrides.zig` holds the closed list of audited projections, and `emit.zig`
  writes files and reports.
- A layout prediction is never the final word: every predicted fact is also emitted as
  a comptime assertion in the generated tree, so a wrong prediction becomes a
  compile-time failure rather than a silent ABI bug.

### PowerShell tools (`tools/`, `tools/tests/`)

- Every script starts with `Set-StrictMode -Version Latest` and
  `$ErrorActionPreference = 'Stop'`.
- Native commands are checked explicitly (`$LASTEXITCODE`), because the tools depend on
  their exit codes.
- Write files as UTF-8 **without** BOM and with LF line endings.
- Tooling must fail loudly: no `continue-on-error`, no swallowed exceptions, no
  partially written output left behind.

### Exporter (`exporter/`)

- .NET 10, C#; **no NuGet packages** — `System.Reflection.Metadata` comes from the SDK.
- Errors are printed as `export failed: <contextual message>` to stderr, with exit code
  `1` for an export failure and `2` for a CLI usage error.
- A failed export removes `manifest.json` so a stale result can never look complete.
- `dotnet build exporter/WinmdExporter -c Release` must produce zero warnings
  (`TreatWarningsAsErrors` is on).
- Changes to the IR shape are documented in `exporter/README.md`, and must also update
  the JSON Schema contract in `schema/ir-v2.schema.json`, the golden fixtures in
  `test/ir-fixtures/`, and the strict loader in `src/ir.zig` in the same change. The
  schema is a structural contract; the Zig loader remains authoritative for the
  semantic checks it cannot express.

### License headers

Most existing source files carry an SPDX identifier comment
(`// SPDX-License-Identifier: ISC` in Zig and C#, `# SPDX-License-Identifier: ISC` in
PowerShell). Keep that convention consistent with the file you are editing. New
documentation files do **not** carry a license header: the license text lives only in
the repository-root `LICENSE` file.

## 7. ABI-affecting changes

If a change alters the emitted ABI — a different field layout, packing, calling
convention, pointer optionality, or architecture coverage — say so explicitly in the
pull request and attach the evidence (`zig-out/reports/abi.json` and the relevant part
of `zig-out/reports/api.json`).

Be honest about coverage. The ABI oracle is a curated high-risk sample, not an
exhaustive proof; see [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) for what the
evidence does and does not cover.

## 8. Reporting problems

- Bugs and feature requests: use the issue templates in
  [`.github/ISSUE_TEMPLATE/`](.github/ISSUE_TEMPLATE/).
- Security problems: follow [`SECURITY.md`](SECURITY.md). Please do not disclose
  exploitable details in a public issue.
- Code of conduct concerns: see [`.github/CODE_OF_CONDUCT.md`](.github/CODE_OF_CONDUCT.md).

By contributing you agree that your contributions are licensed under the ISC license
in [`LICENSE`](LICENSE), and you accept the code of conduct.
