#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""ABI cross-check: C oracle (Windows SDK headers) vs generated Zig bindings.

- compiles test/abi_oracle.c with `zig cc -target x86_64-windows-gnu`
- compiles test/abi_dump.zig against the generated bindings
- runs both on this Windows host and compares `size`/`off` lines
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BINDINGS = os.path.join(os.path.dirname(ROOT), "win32")
ZIG = os.environ.get("ZIG", "zig")
env = dict(os.environ)
env.setdefault("ZIG_GLOBAL_CACHE_DIR", os.path.join(os.path.dirname(ROOT), ".zig-global"))
env.setdefault("ZIG_LOCAL_CACHE_DIR", os.path.join(ROOT, ".zig-cache"))


def run(cmd, cwd):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")
    if p.returncode != 0:
        sys.exit("command failed: " + " ".join(cmd) + "\n" + p.stderr)
    return p.stdout + p.stderr


def main():
    td = os.path.join(ROOT, ".abi-test")
    os.makedirs(td, exist_ok=True)
    c_exe = os.path.join(td, "abi_oracle.exe")
    z_exe = os.path.join(td, "abi_dump.exe")
    run([ZIG, "cc", "-target", "x86_64-windows-gnu", os.path.join(ROOT, "test", "abi_oracle.c"), "-o", c_exe], ROOT)
    c_lines = run([c_exe], ROOT).splitlines()

    z_src = os.path.join(BINDINGS, "_abi_dump.zig")
    shutil.copyfile(os.path.join(ROOT, "test", "abi_dump.zig"), z_src)
    try:
        run([ZIG, "build-exe", "-target", "x86_64-windows-gnu", "-femit-bin=" + z_exe, "_abi_dump.zig"], BINDINGS)
        z_lines = run([z_exe], BINDINGS).splitlines()
    finally:
        os.remove(z_src)

    c_set, z_set = set(c_lines), set(z_lines)
    only_c = sorted(c_set - z_set)
    only_z = sorted(z_set - c_set)
    if only_c or only_z:
        print(f"ABI mismatch: {len(only_c)} C-only lines, {len(only_z)} Zig-only lines")
        for line in only_c[:60]:
            print("  C  : " + line)
        for line in only_z[:60]:
            print("  Zig: " + line)
        sys.exit(1)
    print(f"ABI OK: {len(c_lines)} layout facts match the Windows SDK headers")
    if c_lines != z_lines:
        print("(line order differs, but all facts match)")


if __name__ == "__main__":
    main()
