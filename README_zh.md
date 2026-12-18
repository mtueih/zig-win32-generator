<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# zig-win32-generator

把 Microsoft Win32 元数据（`Windows.Win32.winmd` 与 `Microsoft.Direct3D.D3D12.winmd`）生成按命名空间切分的 Zig 绑定。ECMA-335 解析由 `src/winmd.zig` 自研实现，没有第三方解析器依赖。本项目只负责生成；分发由独立的 `zig-win32` 仓库承担，它托管生成的快照。

## 使用

```powershell
pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 install
$v = pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 pinned-version
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd metadata/Microsoft.Direct3D.D3D12.winmd --out zig-out/win32 --version $v
python tools/run_tests.py --determinism           # 自包含：只生成本地输出，不依赖分发仓库
pwsh -NoProfile -File tools/win32-sdk-metadata.ps1 check-update
```

`install` 校验已有 nupkg 的 SHA-256，通过则复用，否则删除损坏的包或下载新包，校验通过后解压 winmd。`check-update` 在上游出现更新版本时以退出码 2 结束。`pinned-version` 输出固定的元数据版本。版本固定：Win32 元数据版本及其 nupkg SHA-256 记录在 `tools/win32-sdk-metadata.ps1` 中；`zig-version.txt` 锁定 Zig。CI（`.github/workflows/ci.yml`）同样自包含。

## 版本策略

- `zig-win32-generator` 与分发仓库 `zig-win32` 都只跟随最新稳定版 Zig（锁定在 `zig-version.txt`），不再维护按 Zig 版本切分的快照。
- `tools/win32-sdk-metadata.ps1` 中记录 Win32 元数据版本（GitHub release tag 去掉 `v` 前缀的字符串）以及对应的 nupkg SHA-256。只有验证生成稳定后，才会采用更新版本；不保证支持更旧的元数据版本。
- 生成产物的 `GENERATION_REPORT.txt` 记录所用的元数据版本。

## 命名与元数据忠实度

API 名称直接取自 Win32 元数据程序集（`Windows.Win32.winmd` 与 `Microsoft.Direct3D.D3D12.winmd`）：命名空间、类型名、字段、常量与函数名均保持原样，仅做 Zig 关键字转义（`@"..."`）与少量已记录的冲突后缀处理。不采用 marlersoft/zigwin32 的重命名风格。

## 验证

`run_tests.py` 先在被 `.gitignore` 忽略的 `zig-out/win32` 目录生成产物，再对全部 342 个命名空间模块分别以 `x86-windows-gnu`、`x86_64-windows-gnu`、`aarch64-windows-gnu` 三个目标做编译检查。ABI 布局事实通过编译期静态断言与 Windows SDK C 头文件在三个目标上逐一比对。架构约束从元数据继承，并沿引用类型传播。

规则：ISC 许可证；每个源码文件一行 SPDX 头；双语 README；通过 `/git-repo-manager` 创建 GPG 签名提交；仅用 git SSH 推送。
