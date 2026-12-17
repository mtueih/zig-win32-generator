#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""Compile-check every generated namespace module (semantic analysis only, no link).

Each namespace file imports sibling/parent modules, which Zig only allows inside the
module root directory. We therefore wrap each file in a tiny root at the bindings root:

    test { _ = @import("win32/<...>.zig"); }

The namespace file's own generated `test` block references all of its pub declarations,
which forces semantic analysis of the whole namespace.

Usage: python tools/check_all.py [bindings_dir] [jobs]
"""
import concurrent.futures as cf
import os
import subprocess
import sys
import time

bindings_arg = sys.argv[1] if len(sys.argv) > 1 else os.path.join("zig-out", "win32")
jobs = int(sys.argv[2]) if len(sys.argv) > 2 else max(2, (os.cpu_count() or 4) // 2)
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
bindings = os.path.abspath(os.path.join(root, bindings_arg)) if not os.path.isabs(bindings_arg) else bindings_arg
zig = os.environ.get("ZIG", "zig")
TARGETS = tuple(t.strip() for t in os.environ.get(
    "WIN32ZIG_TARGETS", "x86-windows-gnu,x86_64-windows-gnu,aarch64-windows-gnu"
).split(",") if t.strip())
env = dict(os.environ)
env.setdefault("ZIG_GLOBAL_CACHE_DIR", os.path.join(os.path.dirname(root), ".zig-global"))
env.setdefault("ZIG_LOCAL_CACHE_DIR", os.path.join(root, ".zig-cache"))

files = []
for dirpath, _, names in os.walk(os.path.join(bindings, "win32")):
    for n in names:
        if n.endswith(".zig") and n != "zig.zig":
            files.append(os.path.join(dirpath, n))
files.sort()
files.sort(key=lambda p: os.path.getsize(p))


def check(path, target):
    rel = os.path.relpath(path, bindings).replace("\\", "/")
    safe_target = target.replace("-", "_")
    root_name = "_check_" + safe_target + "_" + rel.replace("/", "_").replace(".zig", "") + ".zig"
    root_path = os.path.join(bindings, root_name)
    with open(root_path, "w", encoding="utf-8") as f:
        f.write('test { _ = @import("' + rel + '"); }\n')
    cmd = [zig, "test", "--test-no-exec", "-fno-emit-bin", "-target", target, root_name]
    t0 = time.time()
    try:
        p = subprocess.run(cmd, cwd=bindings, env=env, capture_output=True, text=True, errors="replace")
        return target, rel, p.returncode, time.time() - t0, p.stderr
    finally:
        try:
            os.remove(root_path)
        except OSError:
            pass


def main():
    t0 = time.time()
    failures = []
    done = 0
    jobs_list = [(f, target) for target in TARGETS for f in files]
    with cf.ThreadPoolExecutor(max_workers=jobs) as ex:
        futs = {ex.submit(check, f, target): (f, target) for f, target in jobs_list}
        for fut in cf.as_completed(futs):
            target, rel, rc, dt, err = fut.result()
            done += 1
            if rc != 0:
                failures.append((target, err))
                first = next((l for l in err.splitlines() if ": error:" in l), err.splitlines()[0] if err.splitlines() else "?")
                print(f"[{done}/{len(jobs_list)}] FAIL {target} {rel} ({dt:.1f}s): {first[:240]}", flush=True)
            elif done % 25 == 0 or done == len(jobs_list):
                print(f"[{done}/{len(jobs_list)}] ok ({time.time()-t0:.0f}s elapsed)", flush=True)
    print(f"\nchecked {len(files)} files x {len(TARGETS)} targets in {time.time()-t0:.1f}s; failures: {len(failures)}")
    if failures:
        by_target = {}
        for target, err in failures:
            by_target.setdefault(target, []).append(err)
        for target, errs in by_target.items():
            safe_target = target.replace("-", "_")
            path = os.path.join(bindings, "_check_failures_" + safe_target + ".txt")
            with open(path, "w", encoding="utf-8") as f:
                for err in errs:
                    f.write("=" * 100 + "\n" + err + "\n")
            print("failure details: " + path)
        sys.exit(1)


if __name__ == "__main__":
    main()
