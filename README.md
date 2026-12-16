<div align="right"><strong>English</strong> | <a href="README_zh.md">简体中文</a></div>

# win32zig

Generator that turns Microsoft Win32 metadata (`Windows.Win32.winmd`) into standalone, per-namespace Zig bindings. The generated library lives in a sibling `win32/` project.

## Use

```powershell
python tools/fetch_metadata.py                    # download pinned metadata and winmd-zig
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd --out ../win32 --version 71.0.45-preview
python tools/run_tests.py                         # compile check + ABI + runtime smoke
python tools/update_metadata.py --check           # check for newer win32metadata
```

Version locks: `metadata.lock.json`, `zig-version.txt`. CI: `.github/workflows/ci.yml`.

Repository rules: ISC license; one-line SPDX header in every source file; bilingual READMEs; GPG-signed commits through `/git-repo-manager`; push only via git SSH.
