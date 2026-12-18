<div align="right">

**English** | [简体中文](README_zh.md)

</div>

# zig-win32-generator

Generate Zig bindings for the Windows Win32 API from a pinned [`win32metadata`](https://github.com/microsoft/win32metadata) release.

This repository contains the generator only. It produces a minimal Zig package; generated snapshots are distributed by [`zig-win32`](https://github.com/mtueih/zig-win32).

## Requirements

- Windows (development and CI)
- PowerShell 7
- Zig `0.17.1`, pinned in `lock.json`
- .NET 10 SDK for the C# metadata exporter

## Quick start

```powershell
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
```

The final package is written to `zig-out/package`:

```text
zig-out/package/
├── build.zig
├── build.zig.zon
└── src/
    ├── root.zig
    ├── zig.zig
    └── win32/
```

Equivalent Zig build steps: `zig build run`, `zig build test`, `zig build check`, and `zig build verify`.

## Pipeline

1. **Raw input** — `tools/Get-Win32MetadataPackage.ps1` downloads the pinned nupkg from its GitHub release into `.cache/win32metadata/`. An existing file is reused only when its SHA-256 matches; a mismatch is an error and leaves the file untouched. No force flag is provided.
2. **Unpack and export** — `tools/Expand-Win32MetadataPackage.ps1` extracts every `.winmd` in the package. `exporter/WinmdExporter` reads them with `System.Reflection.Metadata` (Windows Runtime projections disabled) and writes deterministic JSON Lines IR. Unsupported or unknown constructs fail instead of being skipped.
3. **Generate** — the Zig core reads the IR and emits only `src/root.zig`, `src/zig.zig`, and `src/win32/**/*.zig`. Reports and API inventories are written outside the library tree.
4. **Package** — `tools/New-ZigPackage.ps1` is independent of Win32 and of the pinned versions. Given a library source tree containing `src/root.zig`, it adds only `build.zig` and `build.zig.zon`.

## Pins and updates

`lock.json` is the single source of truth for the two project pins:

```json
{
  "zig_version": "0.17.1",
  "win32metadata_version": "71.0.52-preview",
  "win32metadata_nupkg_sha256": "1f1ea98e975ae864619267f4fd8e82b29e58f2658f1057b986a92af2355d1bb6"
}
```

- `tools/Test-Win32MetadataUpdate.ps1` only reports upstream release information as JSON; an available update is not an error.
- `win32metadata-update.yml` creates a tracking issue and a candidate PR, verifies it, and auto-merges only safe additive changes.
- `zig-update.yml` prepares patch candidates automatically; minor and major updates are left for manual migration.
- `verify.yml` runs on pushes, pull requests, and manual dispatch only.

## Verification

`tools/Invoke-Tests.ps1` checks deterministic generation, compiles every generated namespace for `x86-windows-gnu`, `x86_64-windows-gnu`, and `aarch64-windows-gnu`, verifies ABI layout facts against the Windows SDK headers, and runs an x86_64 Windows runtime smoke test.

## License

ISC. See [LICENSE](LICENSE).
