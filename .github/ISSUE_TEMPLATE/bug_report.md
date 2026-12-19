---
name: Bug report
about: Report a defect in the generator, the exporter, the tools, or the generated bindings
title: ""
labels: bug
assignees: ""
---

<!--
Please do not use this template to report security vulnerabilities.
Follow SECURITY.md instead: report privately through GitHub's private
vulnerability reporting, or contact a maintainer directly.
-->

## Summary

<!-- What went wrong, in one or two sentences. -->

## Environment

| Item | Value |
| --- | --- |
| Windows version | <!-- e.g. Windows 11 23H2, build 22631 --> |
| Zig version | <!-- run `zig version`; the repository pins 0.17.1 --> |
| .NET SDK version | <!-- run `dotnet --list-sdks`; the exporter needs .NET 10 --> |
| PowerShell version | <!-- run `pwsh -v` --> |
| Repository commit | <!-- `git rev-parse HEAD` --> |
| Pinned win32metadata | <!-- the `win32metadata_version` and `win32metadata_nupkg_sha256` values from lock.json --> |

## Which component is affected

<!-- Check one. -->
- [ ] Zig generator (`src/`)
- [ ] Metadata exporter (`exporter/`)
- [ ] PowerShell tooling (`tools/`)
- [ ] Generated bindings (the emitted Zig source)
- [ ] Runtime helpers (`runtime/`)
- [ ] Packaging (`packaging/`)
- [ ] CI / workflows (`.github/`)

## Reproduction

<!--
The exact commands, starting from a clean checkout, that reproduce the problem.
Include the tool invocation, the arguments, and the working directory.
-->

```powershell
# Example shape
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Quick
```

```text
Paste any error output, compiler diagnostics, or report contents here.
```

## Expected behaviour

<!-- What you expected to happen. -->

## Actual behaviour

<!-- What happened instead. -->

## Additional context

<!--
For ABI-related reports, also attach the relevant part of zig-out/reports/abi.json
and zig-out/reports/api.json, and say which architecture is involved
(x86, x86_64, or aarch64).
-->
