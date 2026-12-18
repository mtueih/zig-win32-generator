<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# zig-win32-generator

把固定的 [win32metadata](https://github.com/microsoft/win32metadata) 发行版转换为 Zig 绑定。原始输入是 nupkg；包内所有 `.winmd` 程序集都是中间输入。本仓库只生成 Zig library 源码，最小 package 由独立工具组装，供 `zig-win32` 分发仓库使用。

## 使用

```powershell
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism
```

流水线输出：

```text
.cache/win32metadata/       固定的 nupkg 缓存
zig-out/winmd/              解压出的 winmd 程序集与清单
zig-out/ir/                 中立元数据 IR
zig-out/library/            纯 Zig library 源码树
zig-out/package/            最小 Zig package
zig-out/reports/            生成报告与 API 报告
```

构建步骤也通过 `zig build run`、`zig build test`、`zig build check` 和 `zig build verify` 暴露。

## 架构

```text
nupkg
  → PowerShell 解压
  → C# System.Reflection.Metadata 导出器
  → 中立 IR
  → Zig 语义生成
  → 纯 Zig library 源码
  → 通用 package 组装器
```

1. **原始输入**：`Get-Win32MetadataPackage.ps1` 根据固定版本拼出 nupkg URL，并下载到 `.cache/win32metadata/`。已有文件只有 SHA-256 匹配时才复用；不匹配直接报错并保留原文件，不提供 force，也不静默覆盖。
2. **解压与导出**：`Expand-Win32MetadataPackage.ps1` 枚举包内全部 `.winmd`。`exporter/WinmdExporter` 使用 `System.Reflection.Metadata`，关闭 Windows Runtime 投影，输出严格的流式 IR。覆盖范围内的每一行元数据都必须导出；未知构造明确失败，不忽略。
3. **语义生成**：Zig 核心读取 IR，只生成 `src/root.zig`、`src/zig.zig` 和 `src/win32/**/*.zig`，不向 library 树写入项目文件、README、LICENSE 或报告。
4. **package 组装**：`New-ZigPackage.ps1` 与版本和 Win32 无关；只要输入树包含 `src/root.zig`，就只生成 `build.zig`、`build.zig.zon` 和 `src/`。

## 版本锚定

`versions.json` 是 Zig 版本及 win32metadata 版本、nupkg SHA-256 的唯一事实来源。上游仓库固定在工具中。`global.json` 固定导出器使用的 .NET SDK。

更新检查与测试分离：

- `Test-Win32MetadataUpdate.ps1` 只以 JSON 输出上游最新版本；发现更新不是错误。
- `win32metadata-update.yml` 创建跟踪 issue 和候选 PR，运行完整验证，仅在安全的纯新增变更时自动合并。
- `zig-update.yml` 把补丁版本作为候选，副版本和主版本按人工迁移处理。
- `verify.yml` 只在 push、pull request 和手动触发时运行。

## 工具链

- Zig 0.17.1，固定在 `versions.json`。
- .NET 10 SDK，固定在 `global.json`。
- PowerShell 7，用于所有项目工具脚本。

生成器本身不限制宿主平台；Windows x86_64 runtime smoke test 需要 Windows 兼容宿主。CI 在 Windows 上运行。

## 验证

`Invoke-Tests.ps1` 会执行生成、确定性比较、全部命名空间模块在 x86/x86_64/aarch64 的编译检查、针对 Windows SDK 头文件的 ABI 布局断言，以及 Windows runtime smoke test。生成的 API 报告供更新自动化区分纯新增与已有声明变化。

## 规则

ISC 许可证；每个源码文件一行 SPDX 头；双语 README；通过 `/git-repo-manager` 创建 GPG 签名提交；仅用 git SSH 推送。
