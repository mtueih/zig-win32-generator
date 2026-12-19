# Third-party notices

`zig-win32-generator` itself is licensed under the ISC license; the full text is in
[`LICENSE`](LICENSE). This file records the third-party material that the
**generated output** depends on, so that a downstream user of a generated package can
see where the facts in that package come from.

## 1. Upstream material used by the generator

### microsoft/win32metadata

| Field | Value |
| --- | --- |
| Project | [`microsoft/win32metadata`](https://github.com/microsoft/win32metadata) |
| Copyright | Copyright (c) Microsoft Corporation. |
| License | MIT (see the upstream repository's `LICENSE` file) |
| Material used | The Win32 API surface expressed as Windows metadata (`.winmd`) files |

The pinned upstream release is downloaded as the NuGet package
`Microsoft.Windows.SDK.Win32Metadata.<version>.nupkg` from the upstream GitHub release
page. The exact pinned version and the SHA-256 of the nupkg are recorded in
[`lock.json`](lock.json).

The upstream repository's `LICENSE` file states that the repository does not change
the licenses of the original SDK headers used to produce the metadata, and licenses the
metadata itself under the MIT license. For the exact terms that apply to the material
you receive, **the upstream `LICENSE` distributed with the package governs** — see the
upstream project for the authoritative text.

The nupkg also ships a `sdk_license.txt` file containing the Microsoft Windows SDK
license terms that apply to the SDK package as distributed. The metadata files
extracted from that nupkg (`Windows.Win32.winmd` and `Microsoft.Direct3D.D3D12.winmd`)
are covered by the terms shipped with the package.

### Microsoft.Direct3D.D3D12.winmd

`Microsoft.Direct3D.D3D12.winmd` is the separate Direct3D 12 baseline that ships
inside the *same* `Microsoft.Windows.SDK.Win32Metadata.<version>.nupkg` as
`Windows.Win32.winmd`. It is not a separate download and it is not covered by a
separate license file: it is part of the same upstream package, with the same
copyright holder and the same upstream `LICENSE` as
[`microsoft/win32metadata`](https://github.com/microsoft/win32metadata).

The upstream package describes itself as providing "the Win32 API surface as Windows
metadata files, including a separate Windows SDK D3D12 baseline", intended as the
basis for generating language-specific projections.

## 2. What this means for the generated code

The generated Zig bindings are **derived from** the metadata above. Concretely:

- Every namespace, type, enum, constant, field, method, and calling convention in the
  generated source originates from the type and member declarations in
  `Windows.Win32.winmd` and `Microsoft.Direct3D.D3D12.winmd`.
- Field layout, offsets, and packing come from the metadata `ClassLayout` and
  `FieldLayout` tables, except for a small, closed, audited set of overrides listed
  in `src/overrides.zig` (for example the 16-byte alignment of `M128A` and
  `ARM64_NT_NEON128`), which are justified by the Windows SDK headers rather than by
  the metadata.
- Calling conventions come from the metadata `MethodSig` and `ImplMap` tables; x86-only
  conventions such as `thiscall` and `fastcall` are emitted as x86-only and collapse to
  the platform ABI on x86_64 and aarch64.
- The generated code contains **no** Microsoft source code and no SDK header text. It
  is a mechanical projection of metadata declarations into Zig syntax.

No other third-party material is compiled into, vendored by, or redistributed with
the generator. The exporter uses only the .NET base class library
(`System.Reflection.Metadata`, which ships with the SDK) and no NuGet packages.

## 3. Distribution of the generated package

The generated package contains the ISC [`LICENSE`](LICENSE) of this project, and is
intended to also contain this third-party notices file.

**Status of the notices copy step.** As of the current state of the pipeline,
`tools/New-ZigPackage.ps1` copies the repository `LICENSE` into the package but does
**not** yet copy this notices file. Making the package ship both requires two
coordinated changes that are outside the scope of this document:

1. `tools/New-ZigPackage.ps1` must copy `THIRD-PARTY-NOTICES.md` into the package
   root, and
2. `tools/Test-PackageHygiene.ps1` must add the notices file to its expected set of
   package root entries (it currently asserts the exact set
   `LICENSE`, `build.zig`, `build.zig.zon`, `src`, `win32-manifest.json`).

Until those changes land, this file documents the upstream obligations for anyone who
redistributes a generated package; a downstream distributor should include it
alongside the package.

## 4. Attribution

If you redistribute a generated package, keep the following attribution intact:

- the ISC license text of this project, and
- the notice that the generated declarations are derived from
  [`microsoft/win32metadata`](https://github.com/microsoft/win32metadata),
  Copyright (c) Microsoft Corporation, MIT licensed.
