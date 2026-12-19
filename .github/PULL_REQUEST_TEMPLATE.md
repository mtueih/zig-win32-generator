## Summary

<!-- What this pull request changes, and why. -->

## Type of change

- [ ] Bug fix
- [ ] New capability
- [ ] Refactoring / internal cleanup
- [ ] Documentation
- [ ] CI, workflow, or dependency update

## Does this change the emitted ABI?

<!--
Answer precisely. The emitted ABI means: struct sizes, field offsets, packing,
alignment, calling conventions, pointer optionality, architecture coverage, or the
IR schema / exported API surface.

If yes, describe which facts change, for which architectures, and attach the relevant
part of zig-out/reports/abi.json and zig-out/reports/api.json as evidence.
-->
- [ ] No — the generated output is byte-for-byte identical.
- [ ] Yes, and the details are below.

<!-- ABI change details: -->

## Were the generated artifacts updated?

<!--
Generated bindings are normally **not** committed to this repository: the pipeline
writes them under zig-out/, which is git-ignored, and pre-generated snapshots are
distributed by the separate zig-win32 repository.

If you did commit or regenerate artifacts anyway, say which ones and why.
-->
- [ ] No generated artifacts are committed (the usual case; output stays in `zig-out/`).
- [ ] Yes — described below.

<!-- If yes: -->

## Verification performed

<!--
Check every command you actually ran. Do not check a command you did not run.

  dotnet run --project exporter/WinmdExporter -c Release -- --self-test
  pwsh -NoProfile -File tools/tests/Test-PsTools.ps1
  pwsh -NoProfile -File tools/tests/Invoke-VerifyToolTests.ps1
  pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1
  pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
  pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Quick
  pwsh -NoProfile -File tools/Invoke-Tests.ps1
  pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
-->
- [ ] Exporter self-tests
- [ ] PowerShell tool tests
- [ ] Verification tool tests
- [ ] CI governance checks
- [ ] IR schema check
- [ ] `tools/Invoke-Tests.ps1 -Quick`
- [ ] `tools/Invoke-Tests.ps1` (all-namespace compile check)
- [ ] `tools/Invoke-Tests.ps1 -Determinism`
- [ ] Not run — reason below

<!-- If something could not be run, say why (for example: no .NET 10 SDK available). -->

## Checklist

- [ ] The change is focused on one topic.
- [ ] Commit subjects follow Conventional Commits (`feat`, `fix`, `refactor`, `docs`, `ci`, `test`, `chore`).
- [ ] Documentation was updated where behaviour changed.
- [ ] External actions are pinned to a full commit SHA, with the release tag in a comment.
- [ ] New text files are UTF-8 without BOM and use LF line endings.
- [ ] The independent `verify` check passes on this pull request's head commit.

## Notes for reviewers

<!--
Anything a reviewer should look at first: known trade-offs, gaps that remain open,
or parts of the diff that are deliberately rough.
-->
