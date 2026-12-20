# Security policy

## Reporting a vulnerability

Please report security problems through the repository's private security advisory
channel — **GitHub Private vulnerability reporting** (*Security* → *Report a
vulnerability*). This opens a private thread that only the maintainers can read.

If private vulnerability reporting is **not** enabled for this repository, contact a
maintainer directly through the repository owner's GitHub profile. Do **not** open a
public issue as a fallback: a public report gives an attacker a head start, and a
repository without private reporting enabled has no issue visibility setting that
makes an issue "visible only to maintainers".

**Do not disclose exploitable details in a public issue.** A public report gives an
attacker a head start and withdraws the option of a coordinated fix. If you have
already filed a public issue, tell the maintainers so they can treat it as
disclosed.

### What to include

- The affected component: the generator (`src/`), the exporter (`exporter/`), the
  PowerShell tools (`tools/`), or the generated bindings.
- The pinned inputs in use: Zig version, `win32metadata` version and nupkg SHA-256
  from [`lock.json`](lock.json).
- A minimal reproduction, ideally the exact commands and the IR or nupkg involved.
- The impact you observed.

Please do not include third-party credentials, tokens, or personal data in the report.

## Supported versions

Security fixes are made on the current development line (`main`) and released with the
next binding version. Only the most recent binding version is supported; older
snapshots are not patched retroactively.

| Version | Supported |
| --- | --- |
| `0.1.0` (current, pinned in `lock.json`) | Yes |
| Anything older | No |

> **Publication status.** `0.1.0` is the version the current tree produces, as
> recorded in `lock.json`. The repository has **no Git tag and no GitHub release**
> for it yet, so there is no published artifact to report a vulnerability
> against. Once a release exists, this table names the released version. The
> release procedure is in [.github/RELEASE.md](.github/RELEASE.md).

The generator additionally depends on pinned external inputs:

| Input | Pinned value |
| --- | --- |
| Zig | `0.17.1` |
| .NET SDK | `10.0.405` |
| `win32metadata` | `71.0.52-preview`, nupkg SHA-256 `1f1ea98e975ae864619267f4fd8e82b29e58f2658f1057b986a92af2355d1bb6` |
| IR schema | version 2 |

Issues in those upstream projects should be reported to their maintainers
(`ziglang/zig`, `microsoft/win32metadata`); this repository can only pin them to a
different version.

## What counts as a vulnerability here

Because this project emits low-level Win32 bindings, the following are treated as
security-relevant:

- A generated declaration that does not match the real Windows ABI (wrong size,
  offset, packing, alignment, calling convention, or pointer optionality). Such a
  mismatch can cause memory corruption in consumer code that trusts the binding.
- A generator or tool that silently emits a fallback declaration instead of failing
  when the metadata is ambiguous or unsupported.
- A pipeline weakness that lets unverified or tampered metadata reach the generator —
  for example, a hash check that can be bypassed, or an archive extraction that can
  write outside its target directory.
- Anything that executes untrusted input (WinMD content, IR files, archive entries)
  with more privilege than the user running the pipeline.

## What is *not* a vulnerability

- A generated binding that fails to compile, or that is missing a declaration the
  metadata does not contain. Use a bug report for those.
- A mismatch between the generator and a *newer* upstream metadata release, before
  the pin is updated. The pinned version is the supported one.
- Style, formatting, documentation, and performance complaints.
- Reports generated only by automated scanners without a demonstrated impact.

## Response process

| Stage | What happens |
| --- | --- |
| **Acknowledgement** | The maintainers confirm receipt of the report through the private channel. If the report is well-formed, an acknowledgement is expected within a few days. |
| **Assessment** | The report is triaged: is it a real vulnerability, does it affect a supported version, and what is its severity? You are told the assessment, and whether the report is accepted. |
| **Fix** | A fix is prepared on a private branch, verified with the repository's own verification suite (`tools/Invoke-Tests.ps1 -Determinism`, including the ABI cross-check), and reviewed. |
| **Disclosure** | The fix is merged and a new binding version is published. You are credited in the release notes unless you prefer otherwise. If a fix needs a coordinated disclosure window, that window is agreed with you before anything is published. |

Maintainers may ask for reproduction details, and may ask you to confirm the fix. If a
report is declined, the reason is given.
