<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# win32

由 Microsoft Win32 元数据 `__VERSION__` 生成、面向 Zig `__ZIG_VERSION__` 的独立 Zig 包。每个 `Windows.Win32.*` 命名空间一个模块。

```zig
const win32 = @import("win32");
const pid = win32.system.threading.GetCurrentProcessId();
```

结构：`win32.zig`（根模块）、`win32/<namespace>.zig`、`win32/zig.zig`（运行期辅助）。由同级 `win32zig` 项目生成，在其目录执行 `python tools/run_tests.py --determinism --quick` 可校验。
