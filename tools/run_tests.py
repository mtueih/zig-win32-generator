#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""Run the win32zig verification suite (from the win32zig project root).

Usage:
  python tools/run_tests.py            # all checks
  python tools/run_tests.py --quick     # skip the ~2.5 min all-namespace compile check
  python tools/run_tests.py --determinism
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
METADATA_TOOL = os.path.join(ROOT, "tools", "win32-sdk-metadata.ps1")


def pinned_metadata_version():
    return subprocess.check_output(
        ["pwsh", "-NoProfile", "-File", METADATA_TOOL, "pinned-version"],
        text=True,
    ).strip()


METADATA_VERSION = pinned_metadata_version()

BINDINGS = os.path.join(ROOT, "zig-out", "win32")
WINMDS = ["metadata/Windows.Win32.winmd", "metadata/Microsoft.Direct3D.D3D12.winmd"]
ZIG = os.environ.get("ZIG", "zig")
env = dict(os.environ)
env.setdefault("ZIG_GLOBAL_CACHE_DIR", os.path.join(os.path.dirname(ROOT), ".zig-global"))
env.setdefault("ZIG_LOCAL_CACHE_DIR", os.path.join(ROOT, ".zig-cache"))


def run(cmd, cwd=ROOT):
    print("+", " ".join(cmd), flush=True)
    p = subprocess.run(cmd, cwd=cwd, env=env)
    if p.returncode != 0:
        sys.exit(p.returncode)


def generate(out_dir):
    run([ZIG, "build", "-Doptimize=ReleaseFast", "run", "--", *WINMDS,
         "--out", out_dir, "--version", METADATA_VERSION])


def compare_dirs(a, b):
    mismatches = []
    fa = {}
    fb = {}
    for base, out in ((a, fa), (b, fb)):
        for dp, _, ns in os.walk(base):
            if any(part in (".zig-cache", ".git") for part in dp.split(os.sep)):
                continue
            for n in ns:
                p = os.path.join(dp, n)
                rel = os.path.relpath(p, base).replace("\\", "/")
                if rel.startswith("_") or rel.endswith(".pdb"):  # transient test artifacts
                    continue
                out[rel] = open(p, "rb").read()
    for k in sorted(set(fa) | set(fb)):
        if fa.get(k) != fb.get(k):
            mismatches.append(k)
    if mismatches:
        sys.exit("non-deterministic output: " + ", ".join(mismatches[:20]))
    print(f"determinism OK: {len(fa)} files identical")


def main():
    quick = "--quick" in sys.argv
    generate(BINDINGS)  # self-contained: generator always produces its own output
    if "--determinism" in sys.argv:
        other = os.path.join(ROOT, "_regen")
        generate(other)
        compare_dirs(BINDINGS, other)
        shutil.rmtree(other, ignore_errors=True)

    if not quick:
        run([sys.executable, "tools/check_all.py", BINDINGS, "6"])

    run([sys.executable, "tools/abi_check.py", BINDINGS])

    src = os.path.join(ROOT, "test", "runtime_test.zig")
    dst = os.path.join(BINDINGS, "_runtime_test.zig")
    shutil.copyfile(src, dst)
    exe = os.path.join(BINDINGS, "_runtime_test.exe")
    try:
        run([ZIG, "build-exe", "-target", "x86_64-windows-gnu", "-femit-bin=" + exe, "_runtime_test.zig"], BINDINGS)
        run([exe], BINDINGS)
    finally:
        for p in (dst, exe):
            if os.path.exists(p):
                os.remove(p)
    print("all checks passed")


if __name__ == "__main__":
    main()
