#!/usr/bin/env python3
# SPDX-License-Identifier: ISC
"""Fetch or check the pinned Microsoft.Windows.SDK.Win32Metadata release.

Usage:
  python tools/win32metadata.py fetch [--force]
  python tools/win32metadata.py check
  python tools/win32metadata.py version

The metadata version and its nupkg SHA-256 are recorded below. The GitHub
release tag is the version prefixed with "v".
"""
import hashlib
import http.client
import io
import os
import re
import sys
import time
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

VERSION = "71.0.45-preview"
NUPKG_SHA256 = "a41c366df498425d7e0eb0a49f26817f905fc920a81263775375da2dd099e0ca"

RELEASE_TAG = "v" + VERSION
NUPKG_NAME = f"Microsoft.Windows.SDK.Win32Metadata.{VERSION}.nupkg"
NUPKG_URL = f"https://github.com/microsoft/win32metadata/releases/download/{RELEASE_TAG}/{NUPKG_NAME}"
LATEST_URL = "https://github.com/microsoft/win32metadata/releases/latest"

META_DIR = os.path.join(ROOT, "metadata")
NUPKG_PATH = os.path.join(META_DIR, NUPKG_NAME)


def fetch(url, tries=4, timeout=300):
    last = None
    for _ in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "zig-win32-metadata"})
            return urllib.request.urlopen(req, timeout=timeout).read()
        except Exception as e:  # noqa: BLE001
            last = e
            time.sleep(2)
    raise last


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def cmd_fetch(force):
    os.makedirs(META_DIR, exist_ok=True)
    if force or not os.path.exists(NUPKG_PATH):
        data = fetch(NUPKG_URL)
        got = hashlib.sha256(data).hexdigest()
        if got != NUPKG_SHA256:
            sys.exit(f"nupkg sha256 mismatch: {got} != {NUPKG_SHA256}")
        with open(NUPKG_PATH, "wb") as f:
            f.write(data)
        print(f"downloaded {NUPKG_NAME} ({len(data)} bytes)")
    else:
        print(f"already present: {NUPKG_NAME}")

    got = sha256_file(NUPKG_PATH)
    if got != NUPKG_SHA256:
        sys.exit(f"nupkg sha256 mismatch: {got} != {NUPKG_SHA256}")

    with zipfile.ZipFile(NUPKG_PATH) as z:
        for name in z.namelist():
            if not name.lower().endswith(".winmd"):
                continue
            out = os.path.join(META_DIR, os.path.basename(name))
            with open(out, "wb") as f:
                f.write(z.read(name))
            print(f"extracted {out} ({os.path.getsize(out)} bytes)")


def numeric_version(v):
    core = v[1:] if v.startswith("v") else v
    core = core.split("-", 1)[0]
    return tuple(int(part) for part in core.split("."))


def cmd_check():
    conn = http.client.HTTPSConnection("github.com", timeout=30)
    try:
        conn.request("GET", "/microsoft/win32metadata/releases/latest",
                     headers={"User-Agent": "zig-win32-metadata"})
        resp = conn.getresponse()
        location = resp.getheader("Location") or ""
    finally:
        conn.close()
    m = re.search(r"/releases/tag/([^/?#]+)", location)
    if not m:
        sys.exit(f"cannot find latest release tag in Location: {location!r}")
    latest_tag = m.group(1)
    latest = latest_tag[1:] if latest_tag.startswith("v") else latest_tag
    print(f"pinned: {VERSION}")
    print(f"latest: {latest}")
    if numeric_version(latest) > numeric_version(VERSION):
        print("newer win32metadata available")
        sys.exit(2)
    print("up to date")


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cmd = sys.argv[1]
    if cmd == "fetch":
        cmd_fetch("--force" in sys.argv[2:])
    elif cmd == "check":
        cmd_check()
    elif cmd == "version":
        print(VERSION)
    else:
        sys.exit(f"unknown subcommand: {cmd}\n{__doc__}")


if __name__ == "__main__":
    main()
