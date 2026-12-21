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
| `src/oom.zig` | 唯一的内存耗尽退出路径。 |
| `runtime/zig.zig` | 手写辅助：`HRESULT`、`COLORREF`、严格 GUID 解析。 |

`exporter/WinmdExporter` 输出 IR v2（`manifest.json` + `records.jsonl`）。v2 增加 `schemaVersion`/`formatVersion`、完整命名身份的自定义 modifier 和 `systemType`；v1 仍可读取但形状检查更严格。详见 [exporter/README.md](exporter/README.md)。

## 2. 环境要求

- Windows、PowerShell 7。
- [lock.json](lock.json) 指定的精确 Zig 版本。
- [lock.json](lock.json) 指定的精确 .NET 10 SDK 版本（`dotnet_sdk_version`）。
- Python 3（IR schema 校验，`tools/tests/Test-IrSchema.ps1`）。CI 中由固定版本的 `actions/setup-python` 提供；本地可设置 `WIN32ZIG_PYTHON` 指定解释器。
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
  -Name win32 -Version 0.1.0 `
  -Fingerprint 0xb50ba1d100000001 `
  -IrDir zig-out/ir
```

它复制 `src`，补充 `build.zig`/`build.zig.zon`/`win32-manifest.json`，并写入仓库 `LICENSE` 与 `THIRD-PARTY-NOTICES.md`。打包器不依赖 Win32 知识。

包内携带两个职责不同的 Zig 版本。**锚定版本**（`lock.json` 的 `zig_version`，记录在 `win32-manifest.json` 的 `zigVersion`）是生成并验证绑定时使用的精确编译器；它随每次通过验证的升级而递增，属于溯源信息，不是构建约束。**兼容下限**（`lock.json` 的 `package_minimum_zig_version`，写入包 `build.zig.zon` 的 `minimum_zig_version`）是生成源码已知可解析的最老编译器；包的 `build.zig` 只拒绝低于下限的编译器，并在构建编译器与锚定版本不同时打印提示，因为源码树里的 comptime 布局断言会在实际构建的编译器上重新验证 ABI。

兼容升级只移动锚定版本、不动下限；只有当 Zig 版本变化影响生成源码可解析的语法时，才显式通过 `-PackageMinimumZigVersion` 抬升下限。`New-ZigPackage.ps1` 的 `-MinimumZigVersion` 仅用于本地覆盖，流水线始终传入锁定下限。升级编译器时，先安装并选中目标 Zig，再运行 `pwsh -NoProfile -File tools/Update-ZigPin.ps1 -ZigVersion <版本>`；脚本默认保留下限，若单元或 quick 验证失败会恢复原 lock 文件。

### 失败行为

生成器不会留下半成品。输出先渲染到输出目录旁的暂存目录，全部文件写完、全部诊断已知之后，才用一次重命名整体换上。因此失败或被中断的运行会原样保留上一次的输出，而不是留下新旧混合的源码树。

退出码说明失败原因：

| 退出码 | 含义 |
| --- | --- |
| `0` | 已生成源码树并替换输出。 |
| `1` | 命令行用法错误，或 IR 无法加载。 |
| `2` | 生成完成但有命名类型无法投影；诊断会列出全部受影响类型。 |
| `3` | 输出无法写入，或目标目录不可用。 |

内存耗尽会打印诊断并以退出码 `1` 结束，而不是抛出 panic 堆栈。

## 4. 验证

```powershell
# 生成器自身的源码级单元测试
zig build unit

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
pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
pwsh -NoProfile -File tools/tests/Test-PackageZigPin.ps1
pwsh -NoProfile -File tools/tests/Test-ZigPinUpdate.ps1
pwsh -NoProfile -File tools/tests/Test-PackedFlags.ps1
```

等价 Zig build 步骤：`zig build unit`（生成器单元测试）、`zig build test`（`-Quick`）、`zig build check`（默认）、`zig build verify`（`-Determinism`）。

以上测试全部在 `verify` 工作流中执行，因此 `verify` 检查变绿即表示它们在该提交上全部通过。

`tools/Invoke-Tests.ps1` 会先运行 `zig build unit`，因此生成器自身的测试
（包括 IR 加载器的负例）在流水线生成任何内容之前就已校验。`src/unit_tests.zig`
汇总了全部生成器模块，因为 Zig 只从根源文件可达的导入中发现测试。

### ABI oracle 覆盖范围

`tools/Test-Abi.ps1` 将 Zig 编译期事实与 Windows SDK C 头文件交叉校验，覆盖高风险抽样：核心结构、VARIANT/DECIMAL/CY 联合、pack 边界、架构变体、SIMD 对齐、导出函数签名（含 COM 接口指针）。报告写入 `zig-out/reports/abi.json`，含每目标结果、证据与显式 `uncovered` 列表。

**范围限制（如实声明）：**

- 抽样不是全量；通过不代表所有生成声明都 ABI 正确。
- 元数据缺失的 SIMD 对齐（`M128A`、`ARM64_NT_NEON128`）使用封闭、经过审计的 override；报告动态标注证据。`ARM64_NT_CONTEXT` 仅按固定元数据输出 x86/x64，aarch64 记为元数据缺口，不伪造别名。
- 部分元数据 `ClassLayout` 与 SDK C 布局不一致（如 `IPV6_ADDRESS_EX`）；相关事实从 C oracle 排除并记为 gap，不强行让任一侧“通过”。
- 匿名嵌套联合通过父类型大小与合成等价 C 结构校验，不假设不存在的 C typedef。
- 运行时测试覆盖 COM 枚举容量检查，但生成器仍输出原始 ABI 签名，不生成 ergonomic wrapper。

## 5. 版本固定与更新策略

`lock.json` 固定绑定版本、Zig 版本、.NET SDK 版本、元数据版本和 nupkg SHA-256。定时更新工作流只**提出**候选：创建带候选 SHA、验证结果与审查信号的 commit/PR，绝不自动合并。元数据 API diff（`tools/Compare-Win32Api.ps1`）校验 schema-v2 报告与每架构 ABI 细节；未知 schema、缺失信息、布局/调用约定/常量/架构变化均需人工审查。`safeAdditive` 只是信号，不是合并授权。

仓库管理员必须配置分支保护、必需的 `verify` 检查和对候选 head 的人工批准；见 [.github/CI-GOVERNANCE.md](.github/CI-GOVERNANCE.md)。外部 action 固定完整 commit SHA，由 Dependabot 更新。

## 6. 发布

发布流程——确切步骤、tag 命名格式、管理员需要配置的分支保护，以及在 tag 存在之前不得声称什么——写在 [.github/RELEASE.md](.github/RELEASE.md) 中。它有意采用人工手册的形式：单人维护的项目不需要自动发布工作流，而手册不会悄悄地给自己授予写权限。

## 7. 许可证

ISC，见 [LICENSE](LICENSE)。生成的 package 包含该许可证。

本项目是社区项目，与 Microsoft 无隶属、背书或支持关系。Win32、Windows
及其派生元数据是 Microsoft Corporation 的商标。生成的绑定是对公开发布的
元数据的机械投影，不包含任何 Microsoft 源代码，生成结果也未经 Microsoft
审查。
