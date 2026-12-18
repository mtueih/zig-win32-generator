<div align="right"><strong>English</strong> | <a href="README_zh.md">简体中文</a></div>

# zig-win32-generator

Generator that turns Microsoft Win32 metadata (`Windows.Win32.winmd` plus `Microsoft.Direct3D.D3D12.winmd`) into per-namespace Zig bindings. ECMA-335 parsing is implemented in-house in `src/winmd.zig`; there is no third-party parser dependency. It only generates code; distribution is a separate repository (`zig-win32`) hosting the generated snapshot.

## Use

```powershell
pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 install
$v = pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 pinned-version
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd metadata/Microsoft.Direct3D.D3D12.winmd --out zig-out/win32 --version $v
python tools/run_tests.py --determinism           # self-contained: generates locally, no dist repo
pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 check-update
```

`install` verifies an existing nupkg and reuses it if its SHA-256 matches; otherwise it removes the bad archive or downloads it, verifies SHA-256, and extracts the winmds. `check-update` exits with code 2 when a newer upstream release exists. `pinned-version` prints the pinned metadata version. Version pins: the Win32 metadata version and its nupkg SHA-256 live in `tools/win32-sdk-metadata.ps1`; `zig-version.txt` pins Zig. CI (`.github/workflows/ci.yml`) is self-contained.

## Versioning

- Both `zig-win32-generator` and the distribution repository `zig-win32` track the latest stable Zig release (pinned in `zig-version.txt`). No per-Zig-version snapshots are maintained.
- `tools/win32-sdk-metadata.ps1` holds the pinned Win32 metadata version (a GitHub release tag without its `v` prefix) and the matching nupkg SHA-256. A newer release is adopted only after the generator verifies stably against it. Older metadata versions are not a support guarantee.
- `GENERATION_REPORT.txt` records the metadata version used for a generated snapshot.

## Naming and metadata fidelity

API names come verbatim from the Win32 metadata assemblies (`Windows.Win32.winmd` plus `Microsoft.Direct3D.D3D12.winmd`): namespaces, type names, fields, constants and function names are preserved. Only Zig keyword escaping (`@"..."`) and a small documented set of collision suffixes are applied. We do not follow marlersoft/zigwin32 renames.

## Verification

`run_tests.py` generates into the git-ignored `zig-out/win32` directory, then compiles all 342 namespace modules for `x86-windows-gnu`, `x86_64-windows-gnu` and `aarch64-windows-gnu`. ABI layout facts are checked against the Windows SDK C headers with compile-time static assertions on all three targets. Architecture constraints are inherited from the metadata and propagated through referenced types.

Rules: ISC license; one-line SPDX header per source file; bilingual READMEs; GPG-signed commits via `/git-repo-manager`; push only via git SSH.
