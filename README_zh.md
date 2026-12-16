<div align="right"><a href="README.md">English</a> | <strong>简体中文</strong></div>

# win32zig

从 Microsoft Win32 元数据（`Windows.Win32.winmd`）生成按命名空间切分的独立 Zig 绑定库。生成的库位于同级 `win32/` 项目。

## 使用

```powershell
python tools/fetch_metadata.py                    # 下载锁定版本的元数据与 winmd-zig
zig build -Doptimize=ReleaseFast run -- metadata/Windows.Win32.winmd --out ../win32 --version 71.0.45-preview
python tools/run_tests.py                         # 编译检查 + ABI 对照 + 运行时冒烟
python tools/update_metadata.py --check           # 检查是否有新版 win32metadata
```

版本锁定：`metadata.lock.json`、`zig-version.txt`。CI：`.github/workflows/ci.yml`。

仓库规则：ISC 许可证；每个源码文件一行 SPDX 注释头；双语 README；通过 `/git-repo-manager` 创建 GPG 签名提交；仅用 git SSH 推送。
