---
name: Feature request
about: Propose a change to the generator, the exporter, the tooling, or the CI policy
title: ""
labels: enhancement
assignees: ""
---

## Problem

<!--
What cannot be done today, or what is harder than it should be?
Describe the situation rather than the solution.
-->

## Proposed change

<!-- What you would like to happen. -->

## Scope check

<!--
This repository generates Win32 bindings from pinned win32metadata; it does not
distribute snapshots and does not cover WinRT projections, Windows App SDK, WinUI 3,
ARM64EC, or CHPE. Is the proposal inside that scope?
-->
- [ ] The change is inside the generator / exporter / tooling scope of this repository.
- [ ] The change is in the distribution repository ([`zig-win32`](https://github.com/mtueih/zig-win32)).

## Alternatives considered

<!-- Other approaches, and why they are worse. -->

## Impact on the emitted ABI

<!--
Does this change alter the generated output — layout, packing, calling conventions,
pointer optionality, architecture coverage, or the IR schema?
If yes, say which facts change and how they are verified.
-->
- [ ] No change to the emitted ABI.
- [ ] Yes, and the change is described above and backed by `zig-out/reports/abi.json`.

## Verification plan

<!--
Which commands would demonstrate the change works? The repository's own suite is:

  dotnet run --project exporter/WinmdExporter -c Release -- --self-test
  pwsh -NoProfile -File tools/tests/Test-PsTools.ps1
  pwsh -NoProfile -File tools/tests/Invoke-VerifyToolTests.ps1
  pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1
  pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
  pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
-->

## Additional context

<!-- Anything else. -->
