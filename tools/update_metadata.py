#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""Bump metadata.lock.json to the latest Microsoft.Windows.SDK.Win32Metadata release.

Usage:
  python tools/update_metadata.py            # check latest, update lock, regenerate ../win32
  python tools/update_metadata.py --check    # only report; exit 2 if a newer version exists
  python tools/update_metadata.py --with-tests
  python tools/update_metadata.py --version 71.0.45-preview
"""
import hashlib
import io
import json
import os
import subprocess
import sys
import time
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCK = os.path.join(ROOT, "metadata.lock.json")
ZIG = os.environ.get("ZIG", "zig")
env = dict(os.environ)
env.setdefault("ZIG_GLOBAL_CACHE_DIR", os.path.join(os.path.dirname(ROOT), ".zig-global"))
env.setdefault("ZIG_LOCAL_CACHE_DIR", os.path.join(ROOT, ".zig-cache"))


def fetch(url, tries=4, timeout=300):
    last = None
    for _ in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "win32zig-update"})
            return urllib.request.urlopen(req, timeout=timeout).read()
        except Exception as e:  # noqa: BLE001
            last = e
            time.sleep(2)
    raise last


def vkey(v):
    core, _, pre = v.partition("-")
    try:
        nums = tuple(int(x) for x in core.split("."))
    except ValueError:
        nums = (0, 0, 0)
    return (nums, 0 if pre else 1, pre)


def latest_version():
    idx = json.loads(fetch("https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.win32metadata/index.json"))
    return sorted(idx["versions"], key=vkey)[-1]


def main():
    check_only = "--check" in sys.argv
    with_tests = "--with-tests" in sys.argv
    lock = json.load(open(LOCK, encoding="utf-8"))
    latest = latest_version()
    target = None
    if "--version" in sys.argv:
        target = sys.argv[sys.argv.index("--version") + 1]
    print(f"metadata.lock.json: {lock['version']}")
    print(f"nuget latest     : {latest}")
    if check_only:
        sys.exit(0 if vkey(lock["version"]) >= vkey(latest) else 2)
    if target is None:
        target = latest
    if target == lock["version"] and "--force" not in sys.argv:
        print("already at target version; pass --force to regenerate anyway")
        return

    url = f"https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.win32metadata/{target}/microsoft.windows.sdk.win32metadata.{target}.nupkg"
    data = fetch(url)
    nupkg_sha = hashlib.sha256(data).hexdigest()
    winmd = zipfile.ZipFile(io.BytesIO(data)).read("Windows.Win32.winmd")
    winmd_sha = hashlib.sha256(winmd).hexdigest()
    with open(os.path.join(ROOT, "metadata", "Windows.Win32.winmd"), "wb") as f:
        f.write(winmd)
    lock["version"] = target
    lock["url"] = url
    lock["sha256_nupkg"] = nupkg_sha
    lock["sha256_winmd"] = winmd_sha
    with open(LOCK, "w", encoding="utf-8") as f:
        json.dump(lock, f, indent=2)
        f.write("\n")
    print(f"downloaded {target}: nupkg sha256={nupkg_sha} winmd sha256={winmd_sha}")

    p = subprocess.run([ZIG, "build", "-Doptimize=ReleaseFast", "run", "--",
                        "metadata/Windows.Win32.winmd", "--out", os.path.join("..", "win32"), "--version", target],
                       cwd=ROOT, env=env)
    if p.returncode != 0:
        sys.exit(p.returncode)
    print("regenerated ../win32; next: python tools/run_tests.py")
    if with_tests:
        p = subprocess.run([sys.executable, "tools/run_tests.py"], cwd=ROOT, env=env)
        sys.exit(p.returncode)


if __name__ == "__main__":
    main()
