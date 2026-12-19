# CI and dependency-update governance

The scheduled update workflows only propose candidates. They never merge them.
`safeAdditive` and generated-library equality are review signals, not merge
authorization or GitHub environment protection.

## Required repository configuration

A repository administrator must configure branch protection (or an equivalent
ruleset) for `main` before relying on these workflows:

- Require a pull request and at least one human approval; dismiss stale approvals
  when the head SHA changes. Require code-owner review if CODEOWNERS is added.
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
