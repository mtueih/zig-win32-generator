# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Work that is present in the working tree but is not part of a published binding
version yet.

### Added

- `binding_version` in `lock.json` (currently `0.1.0`), so the binding version has a
  single source of truth next to the Zig and metadata pins. The package assembler
  rejects a `-Version` that does not match it.
- `win32-manifest.json` in the generated package, recording `bindingVersion`,
  `metadataVersion`, `zigVersion`, `nupkgSha256`, and `irSchemaVersion`.
- `tools/Test-PackageHygiene.ps1`, which asserts the exact set of package root
  entries, rejects build/test residue (cache directories, executables, PDBs, reparse
  points), and validates the manifest fields.
- `.github/CI-GOVERNANCE.md`, documenting that branch protection, the required
  `verify` check, and human approval are configured by a repository administrator and
  are not created by a workflow file.
- `.github/dependabot.yml`, proposing weekly GitHub Actions updates.
- `tools/tests/Test-CiGovernance.ps1`, a static policy check over the workflows,
  the update jobs, and the governance document.
- `schema/ir-v2.schema.json` plus `schema/README.md`: a standalone JSON Schema
  (draft 2020-12) contract for the IR v2 directory, with golden fixtures in
  `test/ir-fixtures/` and a validator driven by `tools/tests/Test-IrSchema.ps1`.
- `src/layout.zig`: the layout model that predicts record size, alignment, and field
  offsets. Every predicted fact is also emitted as a comptime assertion in the
  generated tree, so a wrong prediction fails at compile time instead of silently
  producing a binding with the wrong ABI.

### Changed

- The package assembler now writes `win32-manifest.json` next to `build.zig`,
  `build.zig.zon`, and the copied `LICENSE`, and takes the metadata fields for that
  manifest from `lock.json`. It rejects a `-Version` that does not match
  `binding_version`, and it retries the directory rename that replaces an existing
  output instead of failing on a transient scanner lock.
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

### Removed

- `README_zh.md`; the Simplified Chinese README is now `README.zh-CN.md`.
- The generator's own WinMD reader: all metadata now reaches the generator through
  the exporter and the strict IR loader, and `src/md.zig` is a compatibility facade
  over the IR model.

## [0.1.0] - 2026-12-18

Initial generator release. This is the first version of the repository as a
standalone generator; generated snapshots are distributed separately by
[`zig-win32`](https://github.com/mtueih/zig-win32).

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
