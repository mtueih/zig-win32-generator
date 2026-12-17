#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""ABI cross-check: Windows SDK C headers vs generated Zig bindings, for all targets.

The Zig side is evaluated at comptime (@compileLog); the C side turns those facts into
_Static_asserts compiled with `zig cc -target <target>`. No executable is run, so the
same check works for x86, x86_64 and aarch64.

Usage: python tools/abi_check.py [bindings_dir]
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BINDINGS = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "zig-out", "win32")
ZIG = os.environ.get("ZIG", "zig")
TARGETS = tuple(t.strip() for t in os.environ.get(
    "WIN32ZIG_TARGETS", "x86-windows-gnu,x86_64-windows-gnu,aarch64-windows-gnu"
).split(",") if t.strip())
env = dict(os.environ)
env.setdefault("ZIG_GLOBAL_CACHE_DIR", os.path.join(os.path.dirname(ROOT), ".zig-global"))
env.setdefault("ZIG_LOCAL_CACHE_DIR", os.path.join(ROOT, ".zig-cache"))


def parse_facts():
    src = open(os.path.join(ROOT, "test", "abi_dump.zig"), encoding="utf-8").read()
    aliases = dict(re.findall(r'^\s*const (\w+) = (win32\.[^;]+);', src, re.M))

    def expand(expr):
        for alias, value in aliases.items():
            expr = re.sub(r'\b' + alias + r'\b', value, expr)
        return expr.strip()

    sizes = re.findall(r'S\("([^"]+)",\s*([^)]+)\);', src)
    offs = re.findall(r'O\("([^"]+)",\s*([^,]+),\s*"([^"]+)"\);', src)
    return [(n, expand(e)) for n, e in sizes], [(n, expand(e), f) for n, e, f in offs]


def run(cmd, cwd):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")


def main():
    sizes, offs = parse_facts()
    if not sizes or not offs:
        sys.exit("no ABI facts found in test/abi_dump.zig")
    td = os.path.join(ROOT, ".abi-test")
    os.makedirs(td, exist_ok=True)

    zig_lines = [
        'const win32 = @import("win32.zig");',
        'const std = @import("std");',
        'fn S(comptime name: []const u8, comptime T: type) void {',
        '    @compileLog(std.fmt.comptimePrint("ABI_FACT size {s} {d} {d}", .{ name, @sizeOf(T), @alignOf(T) }));',
        '}',
        'fn O(comptime name: []const u8, comptime T: type, comptime f: []const u8) void {',
        '    @compileLog(std.fmt.comptimePrint("ABI_FACT off {s} {s} {d}", .{ name, f, @offsetOf(T, f) }));',
        '}',
        'comptime {',
        '    @setEvalBranchQuota(1000000);',
    ]
    for name, expr in sizes:
        zig_lines.append(f'    S("{name}", {expr});')
    for name, expr, field in offs:
        zig_lines.append(f'    O("{name}", {expr}, "{field}");')
    zig_lines.append('}')
    zig_path = os.path.join(BINDINGS, "_abi_static.zig")
    with open(zig_path, "w", encoding="utf-8") as f:
        f.write("\n".join(zig_lines) + "\n")

    c_lines = [
        "/* SPDX-License-Identifier: ISC */",
        "#include <winsock2.h>",
        "#include <windows.h>",
        "#include <commctrl.h>",
        "#include <shellapi.h>",
        "#include <stddef.h>",
    ]
    c_path = os.path.join(td, "abi_static.c")
    obj_path = os.path.join(td, "abi_static.obj")

    failures = 0
    try:
        for target in TARGETS:
            p = run([ZIG, "test", "--test-no-exec", "-fno-emit-bin", "-target", target, "_abi_static.zig"], BINDINGS)
            facts = []
            for line in p.stderr.splitlines():
                for m in re.finditer(r'ABI_FACT size ([A-Za-z0-9_]+) (\d+) (\d+)', line):
                    facts.append(("size", m.group(1), int(m.group(2)), int(m.group(3))))
                for m in re.finditer(r'ABI_FACT off ([A-Za-z0-9_]+) ([A-Za-z0-9_]+) (\d+)', line):
                    facts.append(("off", m.group(1), m.group(2), int(m.group(3))))
            if not facts:
                failures += 1
                print(f"ABI FAIL {target}: no comptime facts extracted\n{p.stderr[:2000]}")
                continue
            # The Zig compile is expected to fail (compileLog). Any real compile error is fatal.
            if "error:" in p.stderr and "@compileLog" not in p.stderr and "found compile log" not in p.stderr:
                # Detect syntax/type errors by checking for diagnostics other than the compile log.
                other = [l for l in p.stderr.splitlines()
                         if ": error:" in l and "found compile log" not in l]
                if other:
                    failures += 1
                    print(f"ABI FAIL {target}: Zig evaluation error: {other[0][:300]}")
                    continue
            c_lines_target = list(c_lines)
            for fact in facts:
                if fact[0] == "size":
                    _, name, size, align = fact
                    c_lines_target.append(f'_Static_assert(sizeof({name}) == {size}, "size {name}");')
                    c_lines_target.append(f'_Static_assert(_Alignof({name}) == {align}, "align {name}");')
                else:
                    _, name, field, off = fact
                    c_lines_target.append(f'_Static_assert(offsetof({name}, {field}) == {off}, "off {name}.{field}");')
            with open(c_path, "w", encoding="utf-8") as f:
                f.write("\n".join(c_lines_target) + "\n")
            cp = run([ZIG, "cc", "-target", target, "-c", c_path, "-o", obj_path], ROOT)
            if cp.returncode != 0:
                failures += 1
                print(f"ABI FAIL {target}: C header static assertions failed\n{cp.stderr[:4000]}")
            else:
                print(f"ABI OK {target}: {len(facts)} layout facts match the Windows SDK headers")
    finally:
        try:
            os.remove(zig_path)
        except OSError:
            pass

    if failures:
        sys.exit(1)


if __name__ == "__main__":
    main()
