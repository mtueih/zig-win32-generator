<div align="right">

[English](README.md) | **简体中文**

</div>

# zig-win32-generator

从固定版本的 [`win32metadata`](https://github.com/microsoft/win32metadata) 生成 Windows Win32 API 的 Zig 绑定。

本仓库只包含生成器，产物是最小 Zig package；生成快照由 [`zig-win32`](https://github.com/mtueih/zig-win32) 分发。

## 环境要求

- Windows（开发和 CI）
- PowerShell 7
- Zig `0.17.1`，固定在 `lock.json`
- 导出器需要 .NET 10 SDK

## 快速开始

```powershell
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
```

最终 package 位于 `zig-out/package`：

```text
zig-out/package/
├── build.zig
├── build.zig.zon
└── src/
    ├── root.zig
    ├── zig.zig
    └── win32/
```

对应的 Zig 构建入口：`zig build run`、`zig build test`、`zig build check`、`zig build verify`。

## 流水线

1. **原始输入**：`tools/Get-Win32MetadataPackage.ps1` 从 GitHub Release 下载固定版本的 nupkg 到 `.cache/win32metadata/`。已有文件仅在 SHA-256 匹配时复用；不匹配直接报错并保留原文件，不提供 force。
2. **解压与导出**：`tools/Expand-Win32MetadataPackage.ps1` 解压包内全部 `.winmd`。`exporter/WinmdExporter` 使用 `System.Reflection.Metadata`（关闭 Windows Runtime 投影）生成确定性的 JSON Lines IR；不支持或未知的构造直接失败，不会忽略。
3. **生成**：Zig 核心读取 IR，只输出 `src/root.zig`、`src/zig.zig` 和 `src/win32/**/*.zig`。报告和 API 清单写到 library 树之外。
4. **打包**：`tools/New-ZigPackage.ps1` 与 Win32 和版本无关。输入任意包含 `src/root.zig` 的 library 源码树，只补充 `build.zig` 和 `build.zig.zon`。

## 版本固定与更新

`lock.json` 是项目两个固定项的唯一来源：

```json
{
  "zig_version": "0.17.1",
  "win32metadata_version": "71.0.52-preview",
  "win32metadata_nupkg_sha256": "1f1ea98e975ae864619267f4fd8e82b29e58f2658f1057b986a92af2355d1bb6"
}
```

- `tools/Test-Win32MetadataUpdate.ps1` 只以 JSON 报告上游版本信息，有更新不算错误。
- `win32metadata-update.yml` 创建跟踪 issue 和候选 PR，完成验证后只自动合并安全的纯新增变更。
- `zig-update.yml` 自动准备补丁版本候选；副版本和主版本留待人工迁移。
- `verify.yml` 只在 push、pull request 和手动触发时运行。

## 验证

`tools/Invoke-Tests.ps1` 检查生成确定性，对 `x86-windows-gnu`、`x86_64-windows-gnu`、`aarch64-windows-gnu` 编译全部生成命名空间，使用 Windows SDK 头文件校验 ABI 布局，并运行 x86_64 Windows runtime smoke test。

## 许可证

ISC，见 [LICENSE](LICENSE)。
