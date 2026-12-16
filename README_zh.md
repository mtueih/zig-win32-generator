<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# win32zig

把 Microsoft Win32 元数据（`Windows.Win32.winmd`）生成按命名空间切分的 Zig 绑定。本项目只负责生成；分发由独立的 `win32` 仓库承担，它托管某个 metadata + Zig 版本组合的快照。

## 使用

```powershell
python tools/fetch_metadata.py
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd --out zig-out/win32 --version 71.0.45-preview
python tools/run_tests.py --determinism           # 自包含：只生成本地输出，不依赖分发仓库
python tools/update_metadata.py --check
```

版本锁定：`metadata.lock.json`、`zig-version.txt`。CI（`.github/workflows/ci.yml`）同样自包含。

规则：ISC 许可证；每个源码文件一行 SPDX 头；双语 README；通过 `/git-repo-manager` 创建 GPG 签名提交；仅用 git SSH 推送。
