<div align="right">

[English](README.md) | **简体中文**

</div>

# zig-win32-generator

从固定版本的 [`win32metadata`](https://github.com/microsoft/win32metadata) 生成可复现、跨架构的 Win32 API Zig 绑定，并以 ABI 事实交叉校验代替“元数据全量导出即正确”的假设。

本仓库只维护生成器、流水线与少量手写运行时代码；预生成的绑定快照由 [`zig-win32`](https://github.com/mtueih/zig-win32) 分发。输出是底层投影：保留 Win32 命名空间、类型、调用约定和显式布局，不额外引入高级抽象。

## 1. 架构

```text
固定版本 win32metadata nupkg（版本 + SHA-256）
               │
       下载、缓存、哈希校验
               ▼
        解压全部 WinMD
               ▼
  WinmdExporter：WinMD → JSON Lines IR v2
               ▼
    Zig 生成器：IR → Zig library 源码树
               ▼
  打包器：补充 build.zig / build.zig.zon / LICENSE
               ▼
     编译、ABI 交叉校验、运行时冒烟测试
```

**library** 指仅含 `src` 的源码树；**package** 指加上 Zig 构建文件和许可证的可分发包。

| 模块 | 职责 |
| --- | --- |
| `src/main.zig` | 命令行、IR 加载、语义整理、诊断与输出。 |
| `src/ir.zig` | 严格解析 manifest/records/类型/签名/自定义属性；兼容旧 v1 与 v2 IR。 |
| `src/lower.zig` | 类型数据库：嵌套、常量、COM 基接口、布局与架构掩码。 |
| `src/zigtype.zig` | 元数据类型 → Zig 类型渲染；COM 接口渲染为可选指针。 |
| `src/overrides.zig` | 原生类型映射、调用约定、经过审计的布局 override。 |
| `src/emit.zig` | 输出声明、报告与 ABI 感知的 API 清单。 |
| `runtime/zig.zig` | 手写辅助：`HRESULT`、`COLORREF`、严格 GUID 解析。 |

`exporter/WinmdExporter` 输出 IR v2（`manifest.json` + `records.jsonl`）。v2 增加 `schemaVersion`/`formatVersion`、完整命名身份的自定义 modifier 和 `systemType`；v1 仍可读取但形状检查更严格。详见 [exporter/README.md](exporter/README.md)。

## 2. 环境要求

- Windows、PowerShell 7。
- [lock.json](lock.json) 指定的精确 Zig 版本。
- .NET 10 SDK（运行导出器）。
- 首次下载元数据或检查更新时需要联网。

## 3. 源码工作流

```powershell
# 完整流水线：下载 → 导出 → 生成 → 打包
pwsh -NoProfile -File tools/Invoke-Win32Pipeline.ps1

# 从已有 IR 生成（不下载、不导出）
zig build run -- --ir zig-out/ir --out zig-out/library `
  --api-report zig-out/reports/api.json `
  --generation-report zig-out/reports/generation.json

# 只查找类型，不生成文件
zig build run -- --ir zig-out/ir --find FILE_INFO_BY_HANDLE_CLASS

# 导出器自测
dotnet run --project exporter/WinmdExporter -c Release -- --self-test

# 单独导出
dotnet run --project exporter/WinmdExporter -c Release -- `
  --manifest zig-out/winmd/assemblies.json --out zig-out/ir
```

`win32zig` 可执行文件只有一个生成接口（没有 `generate`/`gen`/`package`/`check-update` 子命令）：

| 参数 | 作用 |
| --- | --- |
| `--ir <dir>` | 必需。IR 目录，含 `manifest.json` 与 `records.jsonl`。 |
| `--out <dir>` | 除 `--find` 外必需。library 根目录，写入 `src/**`。 |
| `--api-report <path>` | 可选，输出 ABI 感知 API 清单 JSON。 |
| `--generation-report <path>` | 可选，输出生成统计与诊断 JSON。 |
| `--find <name>` | 打印匹配 TypeDef 诊断信息，不写文件。 |

打包是独立 PowerShell 工具：

```powershell
pwsh -NoProfile -File tools/New-ZigPackage.ps1 `
  -LibraryDir zig-out/library -OutputDir zig-out/package `
  -Name win32 -Version 71.0.52-preview `
  -Fingerprint 0xb50ba1d100000001 -MinimumZigVersion 0.17.1
```

它复制 `src`，补充 `build.zig`/`build.zig.zon`，并写入仓库 `LICENSE`。打包器不依赖 Win32 知识。

## 4. 验证

```powershell
# 快速：生成、ABI 交叉校验、运行时冒烟测试（x86_64 Windows）
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Quick

# 增加 x86 / x86_64 / aarch64 全命名空间编译检查
pwsh -NoProfile -File tools/Invoke-Tests.ps1

# 再增加逐文件确定性比较
pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Determinism

# 工具级测试
pwsh -NoProfile -File tools/tests/Test-PsTools.ps1
pwsh -NoProfile -File tools/tests/Invoke-VerifyToolTests.ps1
pwsh -NoProfile -File tools/tests/Test-CiGovernance.ps1
```

等价 Zig build 步骤：`zig build test`（`-Quick`）、`zig build check`（默认）、`zig build verify`（`-Determinism`）。

### ABI oracle 覆盖范围

`tools/Test-Abi.ps1` 将 Zig 编译期事实与 Windows SDK C 头文件交叉校验，覆盖高风险抽样：核心结构、VARIANT/DECIMAL/CY 联合、pack 边界、架构变体、SIMD 对齐、导出函数签名（含 COM 接口指针）。报告写入 `zig-out/reports/abi.json`，含每目标结果、证据与显式 `uncovered` 列表。

**范围限制（如实声明）：**

- 抽样不是全量；通过不代表所有生成声明都 ABI 正确。
- 元数据缺失的 SIMD 对齐（`M128A`、`ARM64_NT_NEON128`）使用封闭、经过审计的 override；报告动态标注证据。`ARM64_NT_CONTEXT` 仅按固定元数据输出 x86/x64，aarch64 记为元数据缺口，不伪造别名。
- 部分元数据 `ClassLayout` 与 SDK C 布局不一致（如 `IPV6_ADDRESS_EX`）；相关事实从 C oracle 排除并记为 gap，不强行让任一侧“通过”。
- 匿名嵌套联合通过父类型大小与合成等价 C 结构校验，不假设不存在的 C typedef。
- 运行时测试覆盖 COM 枚举容量检查，但生成器仍输出原始 ABI 签名，不生成 ergonomic wrapper。

## 5. 版本固定与更新策略

`lock.json` 固定 Zig 版本、元数据版本和 nupkg SHA-256。定时更新工作流只**提出**候选：创建带候选 SHA、验证结果与审查信号的 commit/PR，绝不自动合并。元数据 API diff（`tools/Compare-Win32Api.ps1`）校验 schema-v2 报告与每架构 ABI 细节；未知 schema、缺失信息、布局/调用约定/常量/架构变化均需人工审查。`safeAdditive` 只是信号，不是合并授权。

仓库管理员必须配置分支保护、必需的 `verify` 检查和对候选 head 的人工批准；见 [.github/CI-GOVERNANCE.md](.github/CI-GOVERNANCE.md)。外部 action 固定完整 commit SHA，由 Dependabot 更新。

## 6. 许可证

ISC，见 [LICENSE](LICENSE)。生成的 package 包含该许可证。
