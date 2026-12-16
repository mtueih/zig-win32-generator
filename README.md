# win32zig — generator for the `win32` Zig bindings

**Two projects, one pipeline:**

```
<workspace>/
  win32zig/   ← this generator project (Zig source, tests, tools, version locks)
  win32/      ← generated, standalone Zig package (what users depend on)
```

The generator turns Microsoft's [win32metadata](https://github.com/microsoft/win32metadata)
`Windows.Win32.winmd` into a complete set of Zig 0.17 bindings split by namespace. The
generated library is a plain Zig package with its own `build.zig` / `build.zig.zon`, so it can
be distributed without the generator.

- Generator: <https://github.com/mtueih/win32zig>
- Generated library: <https://github.com/mtueih/win32>

**Positioning:** fully in-house projection (no zigwin32gen / win32json dependency); the only
third-party piece is the ECMA-335 reader `marler8997/winmd-zig` (pinned snapshot under
`tools/winmd-zig/`). We aim to track the **latest win32metadata and Zig** — see “版本策略”.

## Data pipeline

```
NuGet nupkg → metadata/Windows.Win32.winmd (ECMA-335 tables + heaps)
  → src/md.zig (Context) + src/sig.zig + src/attr.zig     tables → typed rows, signature/attribute blobs
  → src/lower.zig                                          classification, arch grouping, namespace tree
  → src/emit.zig + src/zigtype.zig + naming/overrides      per-namespace .zig files
  → ../win32/                                              standalone library package
```

The generator CLI (run from this directory):

```
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd [--out ../win32] [--version 71.0.45-preview]
zig build run -- metadata/Windows.Win32.winmd --find WNDCLASSEXW   # debug: show how a TypeDef was classified
```

`--out` defaults to `../win32`. Generated files are deterministic (no timestamps).

## 版本策略（紧跟最新 win32metadata / Zig）

| 锁定项 | 文件 | 更新方式 |
|---|---|---|
| win32metadata 版本 + sha256 | `metadata.lock.json` | `python tools/update_metadata.py`（自动查 NuGet 最新版 → 下载校验 → 改 lock → 重新生成）；`--check` 只检查是否有新版（有则退出码 2，可用于 CI 定时任务）；`--with-tests` 顺带跑验证 |
| Zig 精确版本 | `zig-version.txt` | 改文件后修 std API 变化并重跑验证；`build.zig` 在编译期用 `@embedFile("zig-version.txt")` 强制精确匹配，保证输出可复现 |
| 元数据下载 | `tools/fetch_metadata.py` | 按 `metadata.lock.json` 下载并校验 sha256 |
| winmd-zig 快照 | `tools/winmd-zig/`（commit 见 lock） | `tools/fetch_metadata.py` 自动下载到该目录；**不入 git**（上游无 LICENSE），需要时手动更新 commit 并重跑验证 |

升级到新版元数据不保证零改动：新 API / 改名可能需要在 `src/overrides.zig` 里补重命名或
映射表；`GENERATION_REPORT.txt` 会列出 collisions、skipped、warnings。

## 验证套件

```powershell
python tools/run_tests.py              # 全量: check_all + ABI + runtime
python tools/run_tests.py --quick      # 跳过全量编译检查
python tools/run_tests.py --determinism --quick   # 连续生成两次逐字节比较
zig build check                        # = python tools/check_all.py ../win32 6
zig build test                         # = python tools/run_tests.py --quick
```

- `tools/check_all.py` — 341 个命名空间模块逐一语义分析（`zig test --test-no-exec -fno-emit-bin -target x86_64-windows-gnu`，每文件包一层临时 root）；
- `tools/abi_check.py` — 用 `zig cc -target x86_64-windows-gnu` 编译 C oracle（mingw Windows SDK 头），与生成结构体比较 size/align/offset（92 条事实）；
- `test/runtime_test.zig` — 本机 x86_64 真跑 GetCurrentProcessId/GetTickCount64/SetLastError/CreateFileA/GetSystemInfo/MultiByteToWideChar/GUID；
- `--determinism` — 两次生成 348 个文件逐字节一致。

**CI 模板**：`ci/github-actions.yml`（push/PR 全量验证 + 每周检查新 win32metadata）。它当前不在 `.github/workflows/` 下，因为推送用的 gh OAuth token 没有 `workflow` scope；给 token 加上该 scope（`gh auth refresh -h github.com -s workflow`）后，把文件复制到 `.github/workflows/ci.yml` 并提交即可启用。模板假设库仓库与生成器同 owner、名为 `win32` 且 checkout 在同级目录。

（`@cImport` 在 Zig 0.17.1 已移除，所以 ABI 对照走 `zig cc` + 双程序输出比较。）

## 实现要点

- **常量**：来自合成 `Apis` 类型的 literal 字段；枚举型常量折叠为 `EnumType.MEMBER`；字符串常量输出 Zig UTF-8 字面量；指针型常量用 `zig.typedConst` 并做符号扩展（`INVALID_HANDLE_VALUE`）。
- **架构变体**：`SupportedArchitecture` 位标志（X86=1、X64=2、Arm64=4，组合值如 6）；同名多架构类型/函数生成私有变体 + `switch (builtin.target.cpu.arch)` 别名（`.x86` / `.x86_64` / `.aarch64`）。
- **结构体**：`extern struct/union`；`ClassLayout.packing_size` 通过字段 `align(pack)` 表达；嵌套类型唯一化命名；位域保留 `_bitfieldN`。
- **枚举**：单比特 `[Flags]` → `packed struct(uN)`；重复值成员在枚举体内以 `pub const` 别名保留。
- **COM**：`extern union { VTable, vtable, inline 包装 }`；`GuidAttribute` → `zig.Guid.initString`；重载方法自动 `_2`/`_3` 后缀。
- **函数**：`pub extern "<dll>" fn ... callconv(.c|.winapi)`；入口名与 Zig 名不同时用 `@extern(.{ .name, .library_name })`。
- **名称**：Zig 关键字 `@"..."`；命名空间 snake_case；参数避免遮蔽；已知冲突 `VK_F → VK_F_TABLE`。

## 已知边界（v1）

- 目标 `x86_64-windows` 已完整验证；`aarch64` 抽查编译通过但未全量验证；`x86` 已知 variadic 调用约定问题待修（`callconv(.winapi)` 在 x86 = stdcall，variadic 不支持）。
- `Microsoft.Direct3D.D3D12.winmd`（第二个程序集）未合并；主 winmd 对 D3D12 类型的引用以 `*anyopaque` 占位（DirectML/WinML/D3D11on12 部分字段 ABI 不正确）。
- 指针默认可空；`NativeArrayInfo`、`MemorySize`、`Retained` 等仅记录未生成 slice/安全包装。
- `zigwin32gen` 无 LICENSE、`winmd-zig` 无 LICENSE；本仓库仅通过构建期依赖使用 winmd-zig，不并入分发产物。
