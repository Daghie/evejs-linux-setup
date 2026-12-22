#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

XPATCH_VERSION = "0.3.2"
SETUP_VERSION = "v1.24.3"
MOD_LU_PATH = Path("mods/x-eve-living-universe/loader.js")
SCRIPT_DIR = Path(__file__).resolve().parent
COMPAT_DIR = SCRIPT_DIR / "compatibility"
STOCK_MANIFEST_GLOB = "market-stock-v*.json"
# Written by the installer and tools/update-evejs-linux.sh from the official release
# zip they installed. It is what lets an EveJS release newer than this Setup's audited
# list run: the Market source must still be byte-for-byte what that zip shipped.
RELEASE_RECEIPT = Path("_local/evejs-linux-setup/release.json")
INTEGRATED_LU_DIR = SCRIPT_DIR / "integrated-lu"
INTEGRATED_LU_MANIFEST = INTEGRATED_LU_DIR / "manifest.json"
INTEGRATED_LU_INSTALL = Path("_local/evejs-linux-integrated-lu/install.json")
XPATCH_INSTALL = Path("_local/x-eve-patch/install.json")
# LU Dev Edition (local only): receipts written when Living Universe was copied into this folder.
DIRECT_LU_INSTALL = Path("_local/living-universe-direct-deploy/install.json")
DIRECT_LU_MANAGED = Path("_local/living-universe-direct-deploy/managed-install.json")
# Living Universe installs made by this Setup through LU's own `lu-update.js install` (schema lu.full-install.v1).
LU_FULL_INSTALL = Path("_local/lu-install/install.json")
LU_STAMP = Path("config/lu-version.json")
LOADER_LU_ROOT = Path("mods/x-eve-living-universe")
XPATCH_SIGNATURES = (
    Path("evejs.config.x-eve.json"),
    Path("server/src/services/xEve/xEveRuntime.js"),
)


class CompatError(RuntimeError):
    pass


def eprint(*args):
    print(*args, file=sys.stderr)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def load_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except Exception as exc:
        raise CompatError(f"Could not parse JSON: {path}\n{exc}") from exc


def tree_digest(root: Path) -> str:
    """Read-only content/metadata digest for an installed loader-style mod tree."""
    if not root.exists():
        return ""
    rows = []
    for p in sorted(root.rglob("*"), key=lambda x: x.as_posix()):
        rel = p.relative_to(root).as_posix()
        st = p.lstat()
        mode = oct(st.st_mode & 0o7777)
        if p.is_symlink():
            rows.append([rel, "symlink", os.readlink(p), mode])
        elif p.is_dir():
            rows.append([rel, "dir", mode])
        elif p.is_file():
            rows.append([rel, "file", p.stat().st_size, sha256_file(p), mode])
        else:
            rows.append([rel, "other", mode])
    payload = json.dumps(rows, separators=(",", ":"), ensure_ascii=False).encode()
    return hashlib.sha256(payload).hexdigest().upper()


def read_evejs_version(repo: Path) -> str:
    data = load_json(repo / "config/version.json")
    return str(data.get("evejsVersion") or data.get("version") or "")


def read_supported_build(repo: Path) -> int | None:
    try:
        return int(load_json(repo / "tools/ClientSETUP/blue_patch_recipe.json")["supportedBuild"])
    except Exception:
        return None


def build_input_records(market_root: Path) -> list[dict]:
    paths: list[Path] = []
    for rel in ("Cargo.toml", "Cargo.lock", "build.rs"):
        p = market_root / rel
        if p.is_file():
            paths.append(p)
    for relroot in ("src", "crates"):
        base = market_root / relroot
        if not base.is_dir():
            continue
        for p in base.rglob("*"):
            if p.is_file() and (p.suffix == ".rs" or p.name in {"Cargo.toml", "build.rs"}):
                paths.append(p)
    records = []
    for p in sorted(set(paths), key=lambda x: x.as_posix()):
        records.append({
            "path": p.relative_to(market_root).as_posix(),
            "size": p.stat().st_size,
            "sha256": sha256_file(p),
        })
    if not records:
        raise CompatError(f"No Rust market build inputs found under {market_root}")
    return records


def dependency_fingerprint(path: Path) -> str:
    """What a package-lock.json actually installs, ignoring the project's own version.

    Mirrors the EveJS updater: every release bumps the root version, which must not
    count as a dependency change."""
    if not path.is_file():
        return ""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return "unreadable:" + sha256_file(path).lower()
    if isinstance(data.get("packages"), dict):
        packages = dict(data["packages"])
        root = dict(packages.get("", {}))
        root.pop("version", None)
        packages[""] = root
        subject = packages
    else:
        subject = {k: data.get(k) for k in ("dependencies", "devDependencies", "optionalDependencies", "peerDependencies")}
    return hashlib.sha256(json.dumps(subject, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def build_source_digest(records: list[dict]) -> str:
    payload = "\n".join(f"{r['path']} {r['sha256']}" for r in records).encode()
    return hashlib.sha256(payload).hexdigest().upper()


def manifest_by_path(records: list[dict]) -> dict[str, dict]:
    return {r["path"]: r for r in records}


def audited_stock_manifests() -> list[tuple[Path, dict]]:
    return [(path, load_json(path)) for path in sorted(COMPAT_DIR.glob(STOCK_MANIFEST_GLOB))]


def match_stock_identity(repo: Path, version: str, records: list[dict]) -> tuple[str, str]:
    """Return (sourceDigest, how it was proven) for stock Market source, or raise."""
    digest = build_source_digest(records)
    for path, manifest in audited_stock_manifests():
        if str(manifest.get("sourceDigest", "")).upper() == digest:
            return digest, f"audited (EveJS {manifest.get('evejsVersion')})"
    receipt_path = repo / RELEASE_RECEIPT
    if receipt_path.is_file():
        receipt = load_json(receipt_path)
        if str(receipt.get("evejsVersion")) != version:
            raise CompatError(
                f"The recorded official release is EveJS {receipt.get('evejsVersion')}, but EveJS {version} is installed.\n"
                "Update with tools/update-evejs-linux.sh (it records the release it installs)."
            )
        if str(receipt.get("marketSourceDigest", "")).upper() != digest:
            raise CompatError(
                "The Market server source differs from the official EveJS release recorded for this folder.\n"
                f"Recorded: {receipt.get('marketSourceDigest')}\nActual:   {digest}\n"
                "Launcher activation is blocked rather than guessing about source ownership."
            )
        return digest, f"official release zip {str(receipt.get('releaseZipSha256', ''))[:12]}"
    raise CompatError(
        f"EveJS {version} Market source is not in this Setup's audited list and no official release is recorded.\n"
        "Re-apply the release with tools/update-evejs-linux.sh <EveJS release zip> (same version is allowed),\n"
        "or update the EveJS Universal Linux Setup."
    )


def record_release(repo: Path, release_dir: Path, zip_path: Path | None) -> dict:
    repo = repo.expanduser().resolve()
    release_dir = release_dir.expanduser().resolve()
    version = read_evejs_version(release_dir)
    if read_evejs_version(repo) != version:
        raise CompatError(f"Installed version {read_evejs_version(repo)!r} is not the release version {version!r}.")
    release_records = build_input_records(release_dir / "externalservices/market-server")
    installed_records = build_input_records(repo / "externalservices/market-server")
    digest = build_source_digest(release_records)
    if build_source_digest(installed_records) != digest:
        raise CompatError("Installed Market source does not match the release it was installed from.")
    receipt = {
        "schema": "evejs-linux-setup-release/1",
        "recordedAtUtc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "setupVersion": SETUP_VERSION,
        "evejsVersion": version,
        "eveBuild": read_supported_build(release_dir),
        "releaseZip": str(zip_path) if zip_path else "",
        "releaseZipSha256": sha256_file(zip_path).lower() if zip_path else "",
        "marketSourceDigest": digest,
        "dependencyFingerprints": {
            name: dependency_fingerprint(release_dir / name) for name in ("package-lock.json", "server/package-lock.json")
        },
    }
    target = repo / RELEASE_RECEIPT
    target.parent.mkdir(parents=True, exist_ok=True)
    temporary = target.with_name(target.name + ".new")
    temporary.write_text(json.dumps(receipt, indent=2) + "\n")
    os.replace(temporary, target)
    return receipt



def detect_partial_xpatch(repo: Path) -> list[str]:
    signatures = []
    for rel in XPATCH_SIGNATURES:
        if (repo / rel).exists():
            signatures.append(rel.as_posix())
    rpc = repo / "externalservices/market-server/src/rpc.rs"
    if rpc.is_file() and sha256_file(rpc) == "F4892EC8D94D40B3BA07B52A55B663B700ADFE4FBBF856B093A35F5CF6D8A096":
        signatures.append("externalservices/market-server/src/rpc.rs (X-Patch 0.3.2 hash)")
    return signatures


def classify_direct_lu(repo: Path, version: str, build: int) -> dict:
    """Accept Living Universe only when every installed LU file still matches its receipt."""
    deployment = load_json(repo / DIRECT_LU_INSTALL)
    managed = load_json(repo / DIRECT_LU_MANAGED)
    if deployment.get("schema") != "living-universe-direct-deployment/2":
        raise CompatError("Direct Living Universe deployment receipt has an unsupported schema.")
    if managed.get("schema") != "living-universe-direct-managed-install/2":
        raise CompatError("Direct Living Universe managed receipt has an unsupported schema.")
    commit = str((deployment.get("source") or {}).get("candidateCommit") or "")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise CompatError("Direct Living Universe receipt has no exact source commit.")
    if str(managed.get("sourceCommit") or "") != commit:
        raise CompatError("Direct Living Universe receipts disagree about the source commit.")
    recorded_root = str(deployment.get("playableRoot") or "")
    if recorded_root and Path(recorded_root).absolute() != repo:
        raise CompatError("Direct Living Universe deployment receipt belongs to a different EveJS path.")
    if str(deployment.get("evejsVersion") or "") != version:
        raise CompatError(f"Living Universe was installed on EveJS {deployment.get('evejsVersion')!r}, but EveJS {version} is installed.")

    records = managed.get("files") or []
    if not records:
        raise CompatError("Direct Living Universe managed receipt lists no files.")
    for record in records:
        rel = str(record.get("path") or "")
        rel_path = Path(rel)
        if not rel or rel_path.is_absolute() or ".." in rel_path.parts:
            raise CompatError(f"Unsafe path in direct Living Universe receipt: {rel!r}")
        installed = repo / rel_path
        if not installed.is_file():
            raise CompatError(f"Direct Living Universe managed file is missing: {rel}")
        if record.get("kind") == "seeded-operator-config":
            continue
        actual_size = installed.stat().st_size
        actual_hash = sha256_file(installed)
        if actual_size != int(record.get("size", -1)) or actual_hash != str(record.get("sha256") or "").upper():
            raise CompatError(
                f"Direct Living Universe managed file changed: {rel}\n"
                f"Expected: {record.get('size')} bytes {record.get('sha256')}\n"
                f"Actual:   {actual_size} bytes {actual_hash}"
            )

    market_records = build_input_records(repo / "externalservices/market-server")
    return {
        "repo": str(repo), "mode": "integrated-lu",
        "marketProfile": f"direct-lu-dev-v{version}-market",
        "evejsVersion": version, "eveBuild": build,
        "identityProof": f"Living Universe receipt {commit[:12]}",
        "label": f"Living Universe dev {commit[:12]} on EveJS {version} (direct)",
        "sourceDigest": build_source_digest(market_records), "marketInputCount": len(market_records),
        "modLivingUniverseActive": False, "modLivingUniversePresent": (repo / MOD_LU_PATH).is_file(),
        "loaderLivingUniverseEnabled": False, "loaderLivingUniverseDigest": "",
        "integratedLivingUniverseActive": True,
        "integratedAuthoritySha256": str(managed.get("sourceTreeSha256") or "").upper(),
        "sourceCommit": commit,
        "xpatchLivingUniverseActive": False, "xpatchVersion": "", "xpatchTrackedDigest": "",
    }


def classify_lu_full_install(repo: Path, version: str, build: int) -> dict:
    """Accept an LU full install: LU's own install record + a valid release stamp.

    File integrity of the program tree is LU's job (`lu-update.js repair`); this authority proves which
    Market source is installed (its digest names the Market build) and that the stamp is coherent."""
    record = load_json(repo / LU_FULL_INSTALL)
    if record.get("schema") != "lu.full-install.v1":
        raise CompatError("The Living Universe install record has an unsupported schema.")
    stamp = load_json(repo / LU_STAMP)
    commit = str(stamp.get("commit") or "")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise CompatError("config/lu-version.json has no exact 40-hex commit; the Living Universe stamp is unusable.")
    if not stamp.get("luRelease") or not isinstance(stamp.get("bundle"), int) or stamp["bundle"] <= 0:
        raise CompatError("config/lu-version.json has no usable luRelease/bundle.")
    if str(stamp.get("evejsVersion") or "") != version:
        raise CompatError(f"The Living Universe stamp says EveJS {stamp.get('evejsVersion')!r}, but EveJS {version} is installed.")
    market_records = build_input_records(repo / "externalservices/market-server")
    return {
        "repo": str(repo), "mode": "integrated-lu",
        # One name for every LU release: the Market build is identified by its source digest, and a release-specific
        # name made a cached build fail verification after every update that left the Market source unchanged.
        "marketProfile": "lu-full-install-market",
        "evejsVersion": version, "eveBuild": build,
        "identityProof": f"Living Universe {stamp['luRelease']} (bundle {stamp['bundle']}) commit {commit[:12]}",
        "label": f"Living Universe {stamp['luRelease']} (bundle {stamp['bundle']}) on EveJS {version}",
        "sourceDigest": build_source_digest(market_records), "marketInputCount": len(market_records),
        "modLivingUniverseActive": False, "modLivingUniversePresent": (repo / MOD_LU_PATH).is_file(),
        "loaderLivingUniverseEnabled": False, "loaderLivingUniverseDigest": "",
        "integratedLivingUniverseActive": True,
        "integratedAuthoritySha256": "",
        "sourceCommit": commit,
        "xpatchLivingUniverseActive": False, "xpatchVersion": "", "xpatchTrackedDigest": "",
    }


def classify(repo: Path) -> dict:
    repo = repo.expanduser().resolve()
    if not repo.is_dir():
        raise CompatError(f"EveJS directory not found: {repo}")
    version = read_evejs_version(repo)
    if not version:
        raise CompatError(f"config/version.json has no EveJS version: {repo}")
    build = read_supported_build(repo)
    if build is None:
        raise CompatError("tools/ClientSETUP/blue_patch_recipe.json names no supported EVE client build.")

    if (repo / LU_FULL_INSTALL).is_file() and not (repo / INTEGRATED_LU_INSTALL).is_file() and not (repo / XPATCH_INSTALL).is_file():
        return classify_lu_full_install(repo, version, build)
    direct_state_present = (repo / DIRECT_LU_INSTALL).is_file()
    direct_managed_present = (repo / DIRECT_LU_MANAGED).is_file()
    if direct_state_present or direct_managed_present:
        if not (direct_state_present and direct_managed_present):
            raise CompatError("Direct Living Universe state is incomplete; both receipts are required.")
        return classify_direct_lu(repo, version, build)

    mod_lu_present = (repo / MOD_LU_PATH).is_file()
    xpatch_state_present = (repo / XPATCH_INSTALL).is_file()
    integrated_present = (repo / INTEGRATED_LU_INSTALL).is_file()
    if integrated_present:
        raise CompatError(
            "Installer-managed Integrated Living Universe state is present, but this is the Stock-only Setup.\n"
            "Nothing was changed. Use a Living-Universe edition compatible with this EveJS release to verify/migrate that installation, "
            "or uninstall LU with the matching authority before using Stock-only."
        )
    if xpatch_state_present:
        state = load_json(repo / XPATCH_INSTALL)
        raise CompatError(
            "Older X-Patch Living Universe state is present and is unsupported by the Stock-only Setup.\n"
            f"Installed X-Patch version: {state.get('pluginVersion')!r}\n"
            f"Recorded EveJS baseline: {state.get('evejsVersion')!r}"
        )
    partial = detect_partial_xpatch(repo)
    if partial:
        raise CompatError(
            "Living-Universe/X-Patch-like source files are present in a Stock-only installation.\n"
            "Launcher activation is blocked rather than guessing about source ownership.\nDetected:\n  - "
            + "\n  - ".join(partial)
        )

    market_root = repo / "externalservices/market-server"
    actual_records = build_input_records(market_root)
    digest, proof = match_stock_identity(repo, version, actual_records)
    loader_digest = tree_digest(repo / LOADER_LU_ROOT) if mod_lu_present else ""
    if mod_lu_present:
        mode = "stock-loader-lu-disabled"
        label = f"Stock EveJS {version} (older loader Living Universe preserved but disabled)"
    else:
        mode = "stock"
        label = f"Stock EveJS {version}"
    return {
        "repo": str(repo), "mode": mode, "marketProfile": f"stock-v{version}-market",
        "evejsVersion": version, "eveBuild": build, "identityProof": proof,
        "label": label, "sourceDigest": digest, "marketInputCount": len(actual_records),
        "modLivingUniverseActive": False, "modLivingUniversePresent": mod_lu_present,
        "loaderLivingUniverseEnabled": False, "loaderLivingUniverseDigest": loader_digest,
        "integratedLivingUniverseActive": False, "integratedAuthoritySha256": "",
        "xpatchLivingUniverseActive": False, "xpatchVersion": "", "xpatchTrackedDigest": "",
    }

def runtime_root_for(repo: Path) -> Path:
    repo_abs = repo.expanduser().resolve()
    identity = hashlib.sha256(str(repo_abs).encode()).hexdigest()[:16]
    return repo_abs.parent / ".evejs-linux-runtime" / identity


def cache_dir_for(info: dict) -> Path:
    repo = Path(info["repo"])
    return runtime_root_for(repo) / "market-builds" / info["sourceDigest"].lower()


def cache_manifest_path(info: dict) -> Path:
    return cache_dir_for(info) / "build.json"


def validate_cached_build(info: dict) -> dict:
    manifest_path = cache_manifest_path(info)
    if not manifest_path.is_file():
        raise CompatError(
            "No verified Market runtime build exists for the currently installed source.\n"
            f"Mode: {info['label']}\nSource digest: {info['sourceDigest']}\n\n"
            "Run the EveJS Universal Linux Installer and choose 'Prepare/Verify Runtime Compatibility'."
        )
    manifest = load_json(manifest_path)
    if str(manifest.get("repo")) != info["repo"]:
        raise CompatError("Cached Market build belongs to a different EveJS path.")
    if str(manifest.get("sourceDigest", "")).upper() != info["sourceDigest"]:
        raise CompatError("Cached Market build source digest does not match the installed source.")
    cached_profile = str(manifest.get("marketProfile"))
    # Builds made by Setup v1.24/v1.24.1 carry a release-specific LU name ("lu-261218.2-market"); the digest above
    # already proves it is the same source, so those are accepted for LU installs.
    legacy_lu = info.get("mode") == "integrated-lu" and re.fullmatch(r"lu-\d{6}\.\d+-market", cached_profile) is not None
    if cached_profile != info["marketProfile"] and not legacy_lu:
        raise CompatError("Cached Market build profile does not match the detected Market source profile.")
    binary = Path(str(manifest.get("binary") or ""))
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise CompatError(f"Cached Market executable is missing/not executable: {binary}")
    actual_hash = sha256_file(binary)
    expected_hash = str(manifest.get("binarySha256") or "").upper()
    if actual_hash != expected_hash:
        raise CompatError(
            f"Cached Market executable hash mismatch.\nExpected: {expected_hash}\nActual:   {actual_hash}"
        )
    return {**info, "runtimeRoot": str(runtime_root_for(Path(info["repo"]))), "marketBinary": str(binary), "marketBinarySha256": actual_hash, "buildManifest": str(manifest_path)}


def preserve_executable_path(value: str) -> Path:
    value = os.path.expandvars(os.path.expanduser(value))
    if not os.path.isabs(value):
        found = shutil.which(value)
        if found:
            value = found
    return Path(os.path.abspath(value))


def validate_cargo(path: Path) -> str:
    if not path.is_file():
        raise CompatError(f"Cargo executable not found: {path}")
    cp = subprocess.run([str(path), "--version"], text=True, capture_output=True)
    output = (cp.stdout + "\n" + cp.stderr).strip()
    if cp.returncode != 0 or not re.search(r"(^|\n)cargo\s+\d", output, re.I):
        raise CompatError(f"Configured Cargo path does not execute Cargo: {path}\n{output}")
    return output.splitlines()[0]


def run_doctor(binary: Path, repo: Path):
    market_root = repo / "externalservices/market-server"
    db = market_root / "data/generated/market.sqlite"
    cfg = market_root / "config/market-server.local.toml"
    if not db.is_file():
        raise CompatError(
            f"Market database is missing: {db}\n"
            "Runtime compatibility preparation never seeds/replaces market.sqlite."
        )
    cp = subprocess.run(
        [str(binary), "--config", "config/market-server.local.toml", "doctor"],
        cwd=market_root,
        text=True,
    )
    if cp.returncode != 0:
        raise CompatError(f"Market doctor failed for candidate executable: {binary}")


def copy_build_inputs(repo: Path, destination: Path, records: list[dict]):
    source_root = repo / "externalservices/market-server"
    destination.mkdir(parents=True, exist_ok=True)
    for record in records:
        rel = Path(record["path"])
        src = source_root / rel
        dst = destination / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst, follow_symlinks=False)


def prepare(repo: Path, cargo_arg: str | None, candidate_binary: str | None = None) -> dict:
    before = classify(repo)
    repo = Path(before["repo"])
    cache_dir = cache_dir_for(before)
    existing_manifest = cache_manifest_path(before)
    if existing_manifest.is_file():
        try:
            result = validate_cached_build(before)
            print(f"[LU-COMPAT] Reusing verified Market build: {result['marketBinary']}", file=sys.stderr)
            return result
        except CompatError:
            pass

    cargo = preserve_executable_path(cargo_arg) if cargo_arg else None
    cargo_version = validate_cargo(cargo) if cargo is not None else ""
    if candidate_binary is None and cargo is None:
        raise CompatError("Cargo is required when no verified candidate Market binary is supplied.")
    records = build_input_records(repo / "externalservices/market-server")

    runtime_root = runtime_root_for(repo)
    runtime_root.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix="market-build-", dir=runtime_root))
    try:
        stage_source = stage / "source"
        stage_target = stage / "target"
        copy_build_inputs(repo, stage_source, records)

        if candidate_binary:
            candidate = Path(candidate_binary).expanduser().resolve()
            if not candidate.is_file() or not os.access(candidate, os.X_OK):
                raise CompatError(f"Candidate Market binary not found/executable: {candidate}")
            built_binary = stage / "market-server"
            shutil.copy2(candidate, built_binary)
            built_binary.chmod(0o755)
        else:
            env = os.environ.copy()
            env["CARGO_TARGET_DIR"] = str(stage_target)
            assert cargo is not None
            env["PATH"] = f"{cargo.parent}:{env.get('PATH','')}"
            print(f"[LU-COMPAT] Building {before['label']} Market daemon from an external read-only source copy...", file=sys.stderr)
            cp = subprocess.run([str(cargo), "build", "--release", "--locked"], cwd=stage_source, env=env)
            if cp.returncode != 0:
                raise CompatError("Cargo failed while building the external compatibility Market binary.")
            built_binary = stage_target / "release/market-server"
            if not built_binary.is_file():
                raise CompatError(f"Cargo completed without creating {built_binary}")

        run_doctor(built_binary, repo)

        # Prove the preparation operation did not alter the classified source.
        after = classify(repo)
        conserved = (
            after["mode"] == before["mode"]
            and after["marketProfile"] == before["marketProfile"]
            and after["sourceDigest"] == before["sourceDigest"]
            and after.get("loaderLivingUniverseDigest", "") == before.get("loaderLivingUniverseDigest", "")
            and after.get("xpatchTrackedDigest", "") == before.get("xpatchTrackedDigest", "")
            and after.get("integratedAuthoritySha256", "") == before.get("integratedAuthoritySha256", "")
        )
        if not conserved:
            raise CompatError(
                "Installed EveJS/Living Universe files changed during compatibility preparation.\n"
                "The prepared binary will not be accepted."
            )

        final_parent = cache_dir.parent
        final_parent.mkdir(parents=True, exist_ok=True)
        final_stage = final_parent / (cache_dir.name + ".new-" + os.urandom(4).hex())
        final_stage.mkdir(parents=False, exist_ok=False)
        final_bin = final_stage / "market-server"
        shutil.copy2(built_binary, final_bin)
        final_bin.chmod(0o755)
        binary_hash = sha256_file(final_bin)
        record = {
            "schema": "evejs-linux-market-runtime/1",
            "createdAtUtc": dt.datetime.now(dt.timezone.utc).isoformat(),
            "repo": before["repo"],
            "evejsVersion": before["evejsVersion"],
            "mode": before["mode"],
            "marketProfile": before["marketProfile"],
            "label": before["label"],
            "sourceDigest": before["sourceDigest"],
            "binary": str(cache_dir / "market-server"),
            "binarySha256": binary_hash,
            "cargo": str(cargo) if cargo is not None else "",
            "cargoVersion": cargo_version,
            "sourcePolicy": (
                "verified-portable-candidate; installed source files not written"
                if candidate_binary else
                "external-copy-build; installed source files not written"
            ),
        }
        (final_stage / "build.json").write_text(json.dumps(record, indent=2) + "\n")
        if cache_dir.exists():
            shutil.rmtree(cache_dir)
        os.rename(final_stage, cache_dir)
        result = validate_cached_build(before)
        print(f"[LU-COMPAT] Prepared Market binary: {result['marketBinary']}", file=sys.stderr)
        return result
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def shell_quote(value: str) -> str:
    return shlex.quote(value)


def emit(result: dict, as_shell: bool, as_json: bool):
    if as_shell:
        pairs = {
            "EVEJS_RUNTIME_MODE": result.get("mode", ""),
            "EVEJS_RUNTIME_LABEL": result.get("label", ""),
            "EVEJS_MARKET_PROFILE": result.get("marketProfile", ""),
            "EVEJS_MARKET_SOURCE_DIGEST": result.get("sourceDigest", ""),
            "EVEJS_MARKET_RUNTIME_BIN": result.get("marketBinary", ""),
            "EVEJS_MARKET_RUNTIME_SHA256": result.get("marketBinarySha256", ""),
            "EVEJS_RUNTIME_ROOT": result.get("runtimeRoot", ""),
            "EVEJS_XPATCH_VERSION": result.get("xpatchVersion", ""),
            "EVEJS_INTEGRATED_LU_ACTIVE": "1" if result.get("integratedLivingUniverseActive") else "0",
            "EVEJS_INTEGRATED_LU_AUTHORITY": result.get("integratedAuthoritySha256", ""),
        }
        for k, v in pairs.items():
            print(f"{k}={shell_quote(str(v))}")
    elif as_json:
        print(json.dumps(result, indent=2))
    else:
        print(f"Mode:          {result.get('label')}")
        print(f"Source digest: {result.get('sourceDigest')}")
        if result.get("marketBinary"):
            print(f"Market binary: {result.get('marketBinary')}")
            print(f"Binary SHA256: {result.get('marketBinarySha256')}")


def self_test():
    manifests = audited_stock_manifests()
    assert manifests, "no audited stock Market manifests"
    for path, stock in manifests:
        assert stock["kind"] == "stock", path
        assert len(stock.get("files") or []) >= 8, path
        assert build_source_digest(stock["files"]) == str(stock["sourceDigest"]).upper(), path
    preserve_executable_path("~/.cargo/bin/cargo")
    print("PASS stock-only compatibility helper self-test")

def unwrap_release_zip(zip_path: Path, out_dir: Path) -> Path:
    """EveJS 261126 ships a wrapper zip: <name>/EveJS-<ver>.zip + EvEJS-Updater.zip + SHA256SUMS.txt.

    If zip_path is such a wrapper, extract the inner release zip into out_dir after checking it
    against the wrapper's SHA256SUMS.txt and return its path. Any other zip is returned unchanged."""
    import zipfile
    zip_path = Path(zip_path)
    try:
        archive = zipfile.ZipFile(zip_path)
    except (zipfile.BadZipFile, OSError):
        return zip_path
    with archive:
        names = [i.filename.replace("\\", "/") for i in archive.infolist() if not i.filename.endswith("/")]
        if any(re.fullmatch(r"(?:[^/]+/)?config/version\.json", n) for n in names):
            return zip_path
        inner = [n for n in names if re.fullmatch(r"(?:[^/]+/)?EveJS-[0-9][0-9.]*\.zip", n, re.I)]
        if len(inner) != 1:
            return zip_path
        member = inner[0]
        sums_name = member.rsplit("/", 1)[0] + "/SHA256SUMS.txt" if "/" in member else "SHA256SUMS.txt"
        if sums_name not in names:
            raise CompatError(f"{zip_path.name} looks like an EveJS wrapper but has no SHA256SUMS.txt to verify {member}.")
        wanted = ""
        for line in archive.read(sums_name).decode("utf-8", "replace").splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[-1].lstrip("*").replace("\\", "/").rsplit("/", 1)[-1] == member.rsplit("/", 1)[-1]:
                wanted = parts[0].lower()
        if not wanted:
            raise CompatError(f"SHA256SUMS.txt in {zip_path.name} does not list {member}.")
        out_dir.mkdir(parents=True, exist_ok=True)
        target = out_dir / member.rsplit("/", 1)[-1]
        digest = hashlib.sha256()
        with archive.open(member) as src, open(target, "wb") as dst:
            for chunk in iter(lambda: src.read(1 << 20), b""):
                digest.update(chunk)
                dst.write(chunk)
        if digest.hexdigest() != wanted:
            target.unlink(missing_ok=True)
            raise CompatError(f"The release zip inside {zip_path.name} fails its SHA-256 check. Download the package again.")
        return target


def main():
    ap = argparse.ArgumentParser(description="EveJS Linux Setup runtime compatibility authority (stock EveJS and Living Universe)")
    sub = ap.add_subparsers(dest="command", required=True)

    for name in ("detect", "verify-runtime"):
        p = sub.add_parser(name)
        p.add_argument("--repo", required=True)
        p.add_argument("--json", action="store_true")
        p.add_argument("--shell", action="store_true")

    p = sub.add_parser("prepare")
    p.add_argument("--repo", required=True)
    p.add_argument("--cargo")
    p.add_argument("--candidate-binary")
    p.add_argument("--json", action="store_true")
    p.add_argument("--shell", action="store_true")


    p = sub.add_parser("record-release")
    p.add_argument("--repo", required=True)
    p.add_argument("--release-dir", required=True)
    p.add_argument("--zip")
    p.add_argument("--json", action="store_true")

    p = sub.add_parser("unwrap")
    p.add_argument("--zip", required=True)
    p.add_argument("--out", required=True)

    sub.add_parser("self-test")
    args = ap.parse_args()

    try:
        if args.command == "self-test":
            self_test()
            return

        if args.command == "unwrap":
            print(unwrap_release_zip(Path(args.zip), Path(args.out)))
            return
        repo = Path(args.repo)
        if args.command == "record-release":
            receipt = record_release(repo, Path(args.release_dir), Path(args.zip) if args.zip else None)
            print(json.dumps(receipt, indent=2) if args.json else
                  f"Recorded official EveJS {receipt['evejsVersion']} release (Market source {receipt['marketSourceDigest'][:16]}).")
            return
        if args.command == "detect":
            result = classify(repo)
        elif args.command == "verify-runtime":
            result = validate_cached_build(classify(repo))
        elif args.command == "prepare":
            result = prepare(repo, args.cargo, args.candidate_binary)
        else:
            raise CompatError("Unknown command")
        emit(result, args.shell, args.json)
    except CompatError as exc:
        eprint(f"[LU-COMPAT ERROR] {exc}")
        raise SystemExit(2)


if __name__ == "__main__":
    main()
