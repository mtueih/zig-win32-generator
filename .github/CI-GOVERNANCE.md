# CI and dependency-update governance

The scheduled update workflows only propose candidates. They never merge them.
`safeAdditive` and generated-library equality are review signals, not merge
authorization or GitHub environment protection.

## Required repository configuration

A repository administrator must configure branch protection (or an equivalent
ruleset) for `main` before relying on these workflows:

- Require a pull request and at least one human approval; dismiss stale approvals
  when the head SHA changes. Require code-owner review: `CODEOWNERS` is present
  and assigns `src/`, `exporter/`, `tools/`, and `.github/workflows/` to the
  maintainer.
- Require the **`verify`** check from `.github/workflows/verify.yml`, with branches
  up to date before merging. This is the independent check on the candidate PR's
  exact head commit, not the update job's local verification result.
- Block force pushes and deletions; do not allow the automation token or admins
  to bypass the required checks. Disable auto-merge for these update PRs unless a
  separate, explicitly reviewed policy is adopted.
- Restrict who can push `automation/*` refs to the intended automation identity.
  The workflows use `--force-with-lease` bound to the observed remote ref; this is
  not a substitute for ref permissions.
- Keep workflow default permissions read-only. The update jobs alone receive
  `contents: write`, `issues: write`, and `pull-requests: write`; no job receives
  administration permission or a personal access token.

GitHub does not create these protections from a workflow file. No protected
environment is claimed or configured here. If an environment is later added for
deployment, its reviewers/rules must be configured separately; it is not a
substitute for branch protection on the candidate commit.

## Candidate identity and review

Each update job records the base SHA, candidate commit SHA, pinned version,
verification outcome, and API/directory comparison in the PR. Before approving,
reviewers must confirm that the PR head still equals the recorded candidate SHA,
inspect the lock-file diff and reports, and wait for the independent `verify`
check on that SHA. A changed head requires a new review and a new check run.
Automation-branch pushes do not need a separate push-triggered run: opening or
updating the same-repository automation PR triggers `pull_request` verification
at its exact head. Fork PRs cannot use the write-scoped update workflow.

The metadata classifier accepts only schema-v2 reports with complete per-arch
variants and ABI details. Unknown schemas/kinds, missing ABI information, layout,
calling-convention, signature, constant, or architecture changes require manual
review. Even a `safeAdditive: true` result does not permit automatic merging.

External actions are pinned to full commit SHAs with their reviewed release tag
in a comment. Dependabot proposes action updates weekly; those proposals receive
the same independent verification and human review.

## Version policy: exact anchor, package floor

The generator requires one exact Zig version. `build.zig` panics unless
`builtin.zig_version` equals the `zig_version` pinned in `lock.json` exactly; a
newer or older Zig is rejected, not merely warned about. This is deliberate: one
exact version keeps generated output byte-for-byte reproducible.

The generated package follows a different rule, because it answers a different
question. Its `build.zig.zon` declares `.minimum_zig_version` from
`package_minimum_zig_version` in `lock.json` — the oldest compiler the
generated sources are known to parse — and its `build.zig` refuses only
compilers older than that floor, printing a note when the building compiler
differs from the recorded anchor. The anchor stays in `win32-manifest.json`
as provenance, and the comptime layout assertions re-verify the ABI on whichever
compiler builds the tree. A compatible Zig upgrade moves the anchor and leaves
the floor alone; the floor changes explicitly when syntax compatibility changes.
The `zig-update` workflow preserves the floor for patch candidates, and
`tools/Update-ZigPin.ps1` defaults to preserving it; `-PackageMinimumZigVersion`
is the explicit override. The `verify` workflow keeps the two roles from
drifting apart: `tools/tests/Test-PackageZigPin.ps1` fails unless the declared
floor equals the locked floor, does not exceed the locked anchor, and the manifest
records the anchor. `.github/RELEASE.md` documents the same constraint.

The IR v2 JSON Schema contract (`schema/ir-v2.schema.json`) is executed in CI by
`tools/tests/Test-IrSchema.ps1`, which the `verify` workflow runs with a pinned
`actions/setup-python` interpreter (exposed to the script as `WIN32ZIG_PYTHON`).
The schema is a structural contract; the Zig loader in `src/ir.zig` remains
authoritative for semantic checks. The `Test-CiGovernance.ps1` static policy
asserts that the IR schema test stays wired into `verify.yml` and that `verify.yml`
uses the locked .NET SDK version rather than a floating `10.0.x`.

The exporter Release self-test includes real WinMD integration and determinism
checks. It requires `zig-out/winmd/assemblies.json`, which the full
`tools/Invoke-Tests.ps1 -Determinism` pipeline generates. Accordingly, `verify`
and both dependency-update workflows run the exporter self-test only after that
pipeline completes; their candidate verification still runs the full pipeline
once, avoiding duplicate expensive generation and validation. All three
workflows install the .NET SDK version from `lock.json` through the
`read-lock` step, including both update workflows. The static CI governance test
checks this step ordering and rejects floating .NET SDK versions in the update
workflows.

See `.github/RELEASE.md` for the concrete, checkable release process and the
branch-protection configuration an administrator must apply.
