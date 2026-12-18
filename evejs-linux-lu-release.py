#!/usr/bin/env python3
"""Finds, downloads and verifies Living Universe release packages (GitHub Releases).

Used by the Setup (install / update) and by the Living Universe launcher (update check).
It never touches an install; the install and update themselves are done by the release's own
`tools/lu-update.js`.

  latest  [--repo SLUG]                 print JSON {tag, release, packageUrl, sha256Url}; exit 3 when unreachable
  newer   CANDIDATE INSTALLED           exit 0 when CANDIDATE (yymmdd.n) is newer than INSTALLED
  installed --install DIR               print the installed luRelease from config/lu-version.json
  fetch   --tag TAG --cache DIR [--repo SLUG] [--package FILE.tar.zst --sha256 HEX|FILE]
                                        download (or use a local package), verify SHA-256, unpack,
                                        print the unpacked release folder
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_REPO = "Daghie/living-universe"
API = "https://api.github.com/repos/{repo}/releases/{which}"
TAG_RE = re.compile(r"^v?(\d{6})\.(\d+)$")
UA = "evejs-linux-setup"  # generic client name; no user data is sent


class ReleaseError(Exception):
    pass


def parse_release(value: str):
    m = TAG_RE.fullmatch(value.strip())
    return (int(m.group(1)), int(m.group(2))) if m else None


def http_get(url: str, timeout: int = 15) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def release_info(repo: str, tag: str | None) -> dict:
    which = f"tags/{tag}" if tag else "latest"
    try:
        data = json.loads(http_get(API.format(repo=repo, which=which)))
    except Exception as exc:
        raise ReleaseError(f"could not reach GitHub: {exc}") from exc
    name = str(data.get("tag_name") or "")
    if not parse_release(name):
        raise ReleaseError(f"release tag {name!r} is not a yymmdd.n Living Universe release")
    pkg = sha = ""
    for asset in data.get("assets") or []:
        n = str(asset.get("name") or "")
        if n.endswith(".tar.zst.sha256"):
            sha = str(asset.get("browser_download_url") or "")
        elif n.endswith(".tar.zst"):
            pkg = str(asset.get("browser_download_url") or "")
    return {"tag": name, "release": name.lstrip("v"), "packageUrl": pkg, "sha256Url": sha}


def download(url: str, target: Path):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as resp, open(target, "wb") as out:
        shutil.copyfileobj(resp, out, 1 << 20)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_expected_sha(value: str) -> str:
    text = Path(value).read_text() if os.path.isfile(value) else value
    m = re.search(r"\b([0-9a-fA-F]{64})\b", text)
    if not m:
        raise ReleaseError("no 64-hex SHA-256 found in the checksum")
    return m.group(1).lower()


def unpack(archive: Path, dest: Path) -> Path:
    if not shutil.which("zstd") or not shutil.which("tar"):
        raise ReleaseError("'zstd' and 'tar' are required to unpack the release")
    zst = subprocess.Popen(["zstd", "-dc", str(archive)], stdout=subprocess.PIPE)
    lst = subprocess.run(["tar", "-t"], stdin=zst.stdout, capture_output=True, text=True)
    zst.stdout.close()
    if zst.wait() != 0 or lst.returncode != 0:
        raise ReleaseError("the package is not a readable .tar.zst")
    verbose = subprocess.Popen(["zstd", "-dc", str(archive)], stdout=subprocess.PIPE)
    vlst = subprocess.run(["tar", "-tv"], stdin=verbose.stdout, capture_output=True, text=True)
    verbose.stdout.close()
    verbose.wait()
    for line in vlst.stdout.splitlines():
        if line[:1] not in ("-", "d"):
            raise ReleaseError(f"the package holds a link or special file, which is not allowed: {line.strip()[:120]}")
    names = [n for n in lst.stdout.split("\n") if n]
    if len(names) != len(vlst.stdout.splitlines()):
        raise ReleaseError("the package holds file names this Setup refuses (odd characters)")
    tops = {n.split("/", 1)[0] for n in names}
    if len(tops) != 1:
        raise ReleaseError("the package must hold exactly one top folder")
    for n in names:
        if n.startswith("/") or ".." in n.split("/"):
            raise ReleaseError(f"unsafe path in the package: {n}")
    dest.mkdir(parents=True, exist_ok=True)
    zst = subprocess.Popen(["zstd", "-dc", str(archive)], stdout=subprocess.PIPE)
    ext = subprocess.run(["tar", "-x", "--no-same-owner", "-C", str(dest)], stdin=zst.stdout)
    zst.stdout.close()
    if zst.wait() != 0 or ext.returncode != 0:
        raise ReleaseError("unpacking the package failed")
    root = dest / next(iter(tops))
    if not (root / "tools" / "lu-update.js").is_file() or not (root / "config" / "lu-version.json").is_file():
        raise ReleaseError("the package has no tools/lu-update.js or no config/lu-version.json stamp")
    return root


def cmd_latest(args):
    try:
        info = release_info(args.repo, None)
    except ReleaseError as exc:
        print(str(exc), file=sys.stderr)
        return 3
    print(json.dumps(info))
    return 0


def cmd_newer(args):
    a, b = parse_release(args.candidate), parse_release(args.installed)
    return 0 if a and b and a > b else 1


def cmd_installed(args):
    try:
        stamp = json.loads((Path(args.install) / "config" / "lu-version.json").read_text())
        print(stamp.get("luRelease", ""))
        return 0
    except (OSError, ValueError):
        return 1


def cmd_fetch(args):
    release = args.tag.lstrip("v")
    if not parse_release(release):
        print("bad release tag", file=sys.stderr)
        return 2
    work = Path(args.cache) / f"v{release}"
    work.mkdir(parents=True, exist_ok=True)
    try:
        archive = work / f"LU-{release}.tar.zst"
        if args.package:
            archive = Path(args.package)
            if not args.sha256:
                raise ReleaseError("--package needs --sha256")
            expected = read_expected_sha(args.sha256)
        else:
            info = release_info(args.repo, f"v{release}")
            if not info["packageUrl"] or not info["sha256Url"]:
                raise ReleaseError(f"release v{release} has no package or checksum asset")
            expected = read_expected_sha(http_get(info["sha256Url"]).decode("utf-8", "replace"))
            if not archive.is_file() or sha256_file(archive) != expected:
                print(f"Downloading Living Universe {release} ...", file=sys.stderr)
                download(info["packageUrl"], archive)
        if sha256_file(archive) != expected:
            if not args.package:
                archive.unlink(missing_ok=True)
            raise ReleaseError("SHA-256 mismatch; the package was rejected")
        print(f"SHA-256 verified: {expected}", file=sys.stderr)
        unpacked = work / "unpacked"
        if unpacked.exists():
            shutil.rmtree(unpacked)
        root = unpack(archive, unpacked)
        stamp = json.loads((root / "config" / "lu-version.json").read_text())
        if str(stamp.get("luRelease")) != release:
            raise ReleaseError(f"the package stamp says {stamp.get('luRelease')!r}, not {release}")
        print(root)
        return 0
    except Exception as exc:
        print(f"[ERROR] {exc}", file=sys.stderr)
        return 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("latest"); p.add_argument("--repo", default=DEFAULT_REPO); p.set_defaults(fn=cmd_latest)
    p = sub.add_parser("newer"); p.add_argument("candidate"); p.add_argument("installed"); p.set_defaults(fn=cmd_newer)
    p = sub.add_parser("installed"); p.add_argument("--install", required=True); p.set_defaults(fn=cmd_installed)
    p = sub.add_parser("fetch")
    p.add_argument("--tag", required=True); p.add_argument("--cache", required=True)
    p.add_argument("--repo", default=DEFAULT_REPO); p.add_argument("--package"); p.add_argument("--sha256")
    p.set_defaults(fn=cmd_fetch)
    args = ap.parse_args()
    sys.exit(args.fn(args))


if __name__ == "__main__":
    main()
