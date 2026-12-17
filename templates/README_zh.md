<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# zig-win32

按命名空间切分的 Win32 Zig 绑定的托管分发快照，由 Microsoft Win32 元数据 `__VERSION__`（`Windows.Win32.winmd` + `Microsoft.Direct3D.D3D12.winmd`）生成，面向 Zig `__ZIG_VERSION__`。

```zig
const win32 = @import("win32");
const pid = win32.system.threading.GetCurrentProcessId();
```

结构：`win32.zig`（根模块）、`win32/<namespace>.zig`、`win32/zig.zig`（运行期辅助）。由 [zig-win32-generator](https://github.com/mtueih/zig-win32-generator) 生成；前者只负责生成，本仓库负责分发。

## 版本策略

本快照跟随最新稳定版 Zig。所使用的 Win32 元数据版本记录在 `GENERATION_REPORT.txt` 和本 README 中。
