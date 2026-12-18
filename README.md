<div align="right"><strong>English</strong> | <a href="README_zh.md">简体中文</a></div>

# zig-win32-generator

Generator that turns a pinned [win32metadata](https://github.com/microsoft/win32metadata) release into Zig bindings. The input is the nupkg itself; every `.winmd` assembly in it is treated as an intermediate input. The generator only builds a Zig library source tree; a separate small tool assembles the minimal package consumed by the `zig-win32` distribution repository.

## Use

```powershell
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
```

The pipeline writes:

```text
.cache/win32metadata/       pinned nupkg cache
zig-out/winmd/              extracted winmd assemblies and manifest
zig-out/ir/                 neutral metadata IR
zig-out/library/            pure Zig library source tree
zig-out/package/            minimal Zig package
zig-out/reports/            generation and API reports
```

Build steps are also exposed through `zig build run`, `zig build test`, `zig build check`, and `zig build verify`.

## Architecture

```text
nupkg
  → PowerShell extraction
  → C# exporter using System.Reflection.Metadata
  → neutral IR
  → Zig semantic generator
  → pure Zig library source
  → generic package assembler
```

1. **Raw input.** `Get-Win32MetadataPackage.ps1` downloads the fixed nupkg URL derived from the pinned version to `.cache/win32metadata/`. An existing file is reused only when its SHA-256 matches; a mismatch is an error and the file is left untouched. There is no force flag and no silent overwrite.
2. **Extraction and export.** `Expand-Win32MetadataPackage.ps1` enumerates all `.winmd` files in the package. The C# project in `exporter/WinmdExporter` uses `System.Reflection.Metadata` with Windows Runtime projections disabled and writes a strict, streaming IR. Every covered metadata row must be exported; unknown constructs fail instead of being ignored.
3. **Semantic generation.** The Zig core reads the IR and produces `src/root.zig`, `src/zig.zig`, and `src/win32/**/*.zig`. It does not generate project files, README, LICENSE, or reports into the library tree.
4. **Package assembly.** `New-ZigPackage.ps1` is version- and Win32-independent. Given any library tree with `src/root.zig`, it writes only `build.zig`, `build.zig.zon`, and `src/`.

## Version pins

`lock.json` is the single source of truth for the pinned Zig version and win32metadata version/nupkg SHA-256. The upstream repository is fixed in the tools. The auxiliary C# exporter targets .NET 10 and does not add another pin to the lock file.

Update checks are separate from testing:

- `Test-Win32MetadataUpdate.ps1` only reports the latest upstream release as JSON; an available update is not a failure.
- `win32metadata-update.yml` creates a tracking issue and candidate PR, runs full verification, and only auto-merges safe additive candidate changes.
- `zig-update.yml` treats patch updates as candidates and minor/major updates as manual migrations.
- `verify.yml` runs only on pushes, pull requests, and manual dispatch.

## Toolchain

- Zig 0.17.1, pinned in `lock.json`.
- .NET 10 SDK for the auxiliary exporter.
- PowerShell 7 for all project tools.

The generator itself is not host-restricted; the Windows x86_64 runtime smoke test requires a Windows-compatible host. CI runs on Windows.

## Verification

`Invoke-Tests.ps1` performs generation, determinism comparison, compile checks for all generated namespace modules on x86, x86_64, and aarch64, ABI layout assertions against Windows SDK headers, and a Windows runtime smoke test. Generated API reports are used by update automation to distinguish additive changes from changes to existing declarations.

## Rules

ISC license; one-line SPDX header per source file; bilingual READMEs; GPG-signed commits via `/git-repo-manager`; push only via git SSH.
