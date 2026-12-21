# Release runbook

This document is the concrete, checkable release process for this repository. It
is the manual runbook an operator follows to cut a release. There is no
automation that merges or tags: every step below is performed by a human who has
already obtained human approval on the candidate.

## Current status (read this first)

**No tag and no GitHub release exist for this repository yet.** The version `0.1.0`
is currently only a value in `lock.json` (`binding_version`) and `CHANGELOG.md`.
It is **not** a published artifact. Until the steps in this document have actually
been performed — a signed, annotated tag pushed and a GitHub release created with
artifacts — nothing may claim that a release exists. Specifically, do not write
"released", "published", "available on the Releases page", or cite a release URL
or tag before the tag and release are real.

## Version source

The single source of truth for the release version is `lock.json`:

- `binding_version` — the package version (semantic version). This is the value
  the generator bakes into `win32-manifest.json` and the generated package's
  `build.zig.zon` `.version`.
- `zig_version` — the exact Zig version the generator requires. The generator's
  `build.zig` panics unless `builtin.zig_version` equals this version exactly.
- `package_minimum_zig_version` — the compatibility floor written into the
  generated package's `build.zig.zon` `.minimum_zig_version`. It changes
  explicitly when a Zig release changes what the generated sources can parse; a
  compatible upgrade of the anchor leaves it unchanged.
- `win32metadata_version` and `win32metadata_nupkg_sha256` — the pinned
  win32metadata nupkg.

A release must be cut from a commit whose `lock.json` has the intended
`binding_version`. The tag name must match that version exactly (see below).

## Tag name format

Use the prefix `v` followed by the exact `binding_version` from `lock.json`, for
example `v0.1.0` for `binding_version: "0.1.0"`. The tag must be **signed and
annotated**:

```sh
# Annotated, signed tag. -s requires a signing key; -m is the tag message.
git tag -s -m "win32zig <binding_version>" v<binding_version>
git push origin v<binding_version>
```

Do not use a lightweight tag. Do not tag a commit whose `lock.json`
`binding_version` differs from the tag's version.

## Ordered release steps

1. Confirm the candidate commit is on `main`, protected by branch protection, and
   has passed the independent `verify` check on that exact head SHA (see
   `.github/CI-GOVERNANCE.md`). No release from an unverified or unmerged commit.
2. Read `lock.json` and record `binding_version`, `zig_version`,
   `package_minimum_zig_version`, `win32metadata_version`, and
   `win32metadata_nupkg_sha256`. These values are what the release will carry.
3. Run the full verification on that exact commit:
   `pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism`
   and confirm it exits 0. Also run the IR schema and CI governance tests:
   `pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1` and
   `pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1`.
4. Build the release package exactly as CI does: run the pipeline so the package
   is generated into `zig-out/package`, then confirm the generated package's
   `build.zig.zon` `.minimum_zig_version` equals `package_minimum_zig_version`,
   does not exceed `zig_version`, and that `win32-manifest.json` records
   `zig_version` (the workflow step `tools/tests/Test-PackageZigPin.ps1`
   enforces this).
5. Create the SHA-256 manifest of the package. Compute the hash of the package
   archive (or each packaged file) and write a `SHA256SUMS` file with one
   `<hash>  <filename>` line per entry. This manifest is what consumers verify
   against; it must be produced from the actual bytes that will be published.
6. Produce provenance. Record the commit SHA, the `lock.json` values from step 2,
   the tool versions used (Zig `zig_version`, .NET SDK, Python), and the date. The
   provenance must name the exact commit and exact lock values so the release can
   be reproduced.
7. Create the signed, annotated tag `v<binding_version>` on the verified commit and
   push it (see the tag section above).
8. Create a GitHub release from that tag:
   - Title: the tag name, `v<binding_version>`.
   - Body: a short note plus the provenance from step 6 and the SHA-256 manifest
     from step 5 (or a link to them).
   - Attach the package archive and the `SHA256SUMS` manifest as release assets.
   - Mark it as a prerelease only if `binding_version` is itself a prerelease.
9. Verify the published artifacts: download the attached package, recompute its
   SHA-256, and confirm it matches the `SHA256SUMS` manifest. Only after this
   verification may the release be described as published.

## Branch protection / ruleset configuration (administrator)

A repository administrator must configure branch protection or a ruleset for `main`
before relying on this runbook. This is a manual GitHub setting; no workflow file
creates it. Configure:

- Require a pull request before merging, with at least one human approval.
- Dismiss stale approvals when the head SHA changes.
- Require the **`verify`** check from `.github/workflows/verify.yml` to pass, and
  require branches to be up to date before merging.
- Block force pushes and branch deletions.
- Do not allow the automation token or admins to bypass the required checks.
- Restrict pushes to `automation/*` refs to the intended automation identity only.

If an administrator adds a protected environment for deployment later, its
reviewers and rules must be configured separately; it is not a substitute for
branch protection on the candidate commit.

## What MUST NOT be claimed before a tag exists

Until the tag and GitHub release above have actually been created and verified:

- Do not claim a release, publication, or availability.
- Do not cite a release URL, tag, or download asset that does not exist.
- Do not describe `0.1.0` (or any version) as published. It is only a version
  string in `lock.json` and `CHANGELOG.md`.
