<div align="right"><strong>English</strong> | <a href="README_zh.md">简体中文</a></div>

# win32zig

Generator that turns Microsoft Win32 metadata (`Windows.Win32.winmd`) into per-namespace Zig bindings. It only generates code; distribution is a separate repository (`win32`) hosting a snapshot for one metadata + Zig combination.

## Use

```powershell
python tools/fetch_metadata.py
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd --out zig-out/win32 --version 71.0.45-preview
python tools/run_tests.py --determinism           # self-contained: generates locally, no dist repo
python tools/update_metadata.py --check
```

Version locks: `metadata.lock.json`, `zig-version.txt`. CI (`.github/workflows/ci.yml`) is self-contained.

Rules: ISC license; one-line SPDX header per source file; bilingual READMEs; GPG-signed commits via `/git-repo-manager`; push only via git SSH.
