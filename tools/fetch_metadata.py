#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""Fetch the pinned Win32 metadata (winmd) and the pinned winmd-zig dependency.

Usage: python tools/fetch_metadata.py [--force]

Reads metadata.lock.json, downloads the NuGet package, verifies SHA-256 hashes,
and extracts Windows.Win32.winmd into metadata/. Also extracts the pinned
winmd-zig snapshot into tools/winmd-zig/ when missing.
"""
import hashlib
import io
import json
import os
import sys
import time
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def fetch(url, tries=4, timeout=300):
    last = None
    for _ in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "win32zig-fetch"})
            return urllib.request.urlopen(req, timeout=timeout).read()
        except Exception as e:  # noqa: BLE001
            last = e
            time.sleep(2)
    raise last


def main():
    force = "--force" in sys.argv
    lock = json.load(open(os.path.join(ROOT, "metadata.lock.json"), encoding="utf-8"))
    meta_dir = os.path.join(ROOT, "metadata")
    os.makedirs(meta_dir, exist_ok=True)
    winmd_path = os.path.join(meta_dir, lock["winmd"])

    if force or not os.path.exists(winmd_path):
        data = fetch(lock["url"])
        got = hashlib.sha256(data).hexdigest()
        if got != lock["sha256_nupkg"]:
            sys.exit(f"nupkg sha256 mismatch: {got} != {lock['sha256_nupkg']}")
        winmd = zipfile.ZipFile(io.BytesIO(data)).read(lock["winmd"])
        got = hashlib.sha256(winmd).hexdigest()
        if got != lock["sha256_winmd"]:
            sys.exit(f"winmd sha256 mismatch: {got} != {lock['sha256_winmd']}")
        with open(winmd_path, "wb") as f:
            f.write(winmd)
        print(f"extracted {winmd_path} ({len(winmd)} bytes)")
    else:
        print(f"already present: {winmd_path}")

    dest = os.path.join(ROOT, "tools", "winmd-zig")
    if force or not os.path.isdir(dest):
        data = fetch(lock["winmd_zig_url"])
        z = zipfile.ZipFile(io.BytesIO(data))
        names = z.namelist()
        prefix = names[0].split("/")[0]
        for n in names:
            if n.endswith("/"):
                continue
            out = os.path.join(dest, *n[len(prefix) + 1:].split("/"))
            os.makedirs(os.path.dirname(out), exist_ok=True)
            with open(out, "wb") as f:
                f.write(z.read(n))
        print(f"extracted winmd-zig @ {lock['winmd_zig_commit']} into {dest}")
    else:
        print(f"already present: {dest}")


if __name__ == "__main__":
    main()
