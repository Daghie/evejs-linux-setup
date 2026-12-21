#!/usr/bin/env python3
"""Progress bar for an LU update (reads the progress file LU's own update tool writes).

  run   --install DIR -- CMD...     run CMD (the lu-update.js update command), show its lines and a bar; exit with its code
  watch --install DIR               only show the bar of an update somebody else is running (read-only)

LU's `update` rewrites <install>/_backup/lu-data/.lu-update-progress.json on every step and removes it when it
exits. The percentage is an estimate: each step has a share of the total (measured on real updates: the verified
backup of the data is by far the longest step, so inside it the share follows the bytes copied so far).
Without a terminal the bar becomes one "[progress] NN%" line per change.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

PROGRESS = "_backup/lu-data/.lu-update-progress.json"
# (step marker, share of the whole run in %), from two real updates (data of 1.2 GB: checked 22-47 s, backup 360-467 s,
# world migration 39-49 s, everything else under a second). Order = order of the run. Unknown markers count 0.5 %.
STEPS = [
    ("checked", 6), ("preparing", 0.5), ("backed-up", 82), ("program-saved", 0.5), ("apply-file", 1),
    ("guard-in", 0.5), ("guard-verified", 0.5), ("applied", 0.5), ("node-modules", 3), ("published-converted-world", 1),
    ("migrated-world", 9), ("migrated-market", 0.5), ("migrated", 0.5), ("verify", 1.5), ("verified", 0), ("committed", 0),
]
LABELS = {
    "start": "starting", "checked": "checking the plan", "preparing": "preparing", "backed-up": "backing up your data", "snapshot": "taking the safety snapshot",
    "program-saved": "saving program files", "apply-file": "writing new files", "guard-in": "installing the start guard",
    "guard-verified": "checking the start guard", "applied": "files applied", "node-modules": "installing packages",
    "published-converted-world": "converting the world", "migrated-world": "migrating the world",
    "migrated-market": "migrating the market", "migrated": "finishing the migration", "verify": "verifying", "verified": "verifying",
    "committed": "done",
}


def dir_bytes(path: Path) -> int:
    total = 0
    try:
        for root, _dirs, files in os.walk(path):
            for name in files:
                try:
                    total += os.lstat(os.path.join(root, name)).st_size
                except OSError:
                    pass
    except OSError:
        pass
    return total


def data_bytes(install: Path) -> int:
    """Rough size of what the verified backup copies (world, market, chat, images, certs, content packs)."""
    total = 0
    store = install / "_local/gameStore"
    try:
        for entry in store.iterdir():
            if entry.is_file() and ".sqlite" in entry.name:
                total += entry.stat().st_size
            elif entry.name in ("content-packs", "images"):
                total += dir_bytes(entry)
    except OSError:
        pass
    for rel in ("externalservices/market-server/data", "_local/chat", "_local/images", "_local/skinr", "_local/certs"):
        total += dir_bytes(install / rel)
    return max(total, 1)


class Meter:
    def __init__(self, install: Path, child_pid: int | None = None):
        self.install = install
        self.child_pid = child_pid
        self.io_base = self.child_written()
        self.total_data = data_bytes(install)
        # The backup is written into a temporary folder that only gets its final name when it is complete, so the bytes
        # copied so far are the growth of the whole backup root since the run started.
        self.backup_root = install / "_backup/lu-data"
        self.baseline = dir_bytes(self.backup_root)
        self.backup_started = None
        self.started = time.time()
        self.last_pct = 0.0
        self._bytes_at = 0.0
        self._bytes = 0

    def child_written(self) -> int | None:
        """Bytes the update process (and no one else) has written so far, from /proc: works wherever the backup is written."""
        if not self.child_pid:
            return None
        try:
            for line in Path(f"/proc/{self.child_pid}/io").read_text().splitlines():
                if line.startswith("wchar:"):
                    return int(line.split()[1])
        except (OSError, ValueError):
            pass
        return None

    def read(self):
        try:
            return json.loads((self.install / PROGRESS).read_text())
        except (OSError, ValueError):
            return None

    def snapshot(self):
        data = self.read()
        if not data:
            return None
        done = {s["step"] for s in data.get("steps", [])}
        step = data.get("step", "start")
        pct = 0.0
        for name, share in STEPS:
            if name in done:
                pct += share
        done_unknown = sum(0.5 for s in data.get("steps", []) if s["step"] not in dict(STEPS))
        pct += done_unknown
        detail = ""
        eta_text = ""
        # The copy phase: after "preparing" and until "backed-up" is done (a fast-class update also has a "snapshot" step in it).
        if "preparing" in done and "backed-up" not in done:
            now = time.time()
            if self.backup_started is None:
                self.backup_started = now
            if now - self._bytes_at > 2:
                written = self.child_written()
                if written is not None and self.io_base is not None:
                    self._bytes = max(written - self.io_base, 0)
                else:
                    self._bytes = max(dir_bytes(self.backup_root) - self.baseline, 0)
                self._bytes_at = now
            frac = min(self._bytes / self.total_data, 0.99)
            pct += dict(STEPS)["backed-up"] * frac
            detail = f" {min(self._bytes, self.total_data) / 2**20:,.0f} of about {self.total_data / 2**20:,.0f} MB"
            step = "snapshot" if "snapshot" in (step, ) else "backed-up"
            spent = now - self.backup_started
            # an estimate only once it rests on something: a few percent copied and at least 20 s of rate
            if frac >= 0.03 and spent >= 20:
                minutes = ((self.total_data - self._bytes) / (self._bytes / spent) + 90) / 60
                if minutes <= 240:
                    eta_text = f", about {max(int(minutes), 1)} min left"
        pct = min(max(pct, self.last_pct), 99.0)
        self.last_pct = pct
        elapsed = time.time() - self.started
        if eta_text:
            eta = eta_text
        elif "preparing" in done and "backed-up" in done and pct >= 60:
            eta = f", about {int(elapsed * (100 - pct) / pct / 60) + 1} min left"
        else:
            eta = ""
        return pct, f"{LABELS.get(step, step)}{detail}{eta}"


def bar(pct: float, text: str, width: int = 30) -> str:
    filled = int(width * pct / 100)
    return f"[{'#' * filled}{'-' * (width - filled)}] {pct:4.0f}%  {text}"


class Renderer:
    def __init__(self, meter: Meter):
        self.meter = meter
        self.tty = sys.stderr.isatty()
        self.lock = threading.Lock()
        self.shown = ""
        self.stop = threading.Event()
        self.last_logged = -10.0

    def draw(self):
        snap = self.meter.snapshot()
        if not snap:
            return
        pct, text = snap
        line = bar(pct, text)
        with self.lock:
            if self.tty:
                try:
                    cols = os.get_terminal_size(2).columns
                except OSError:
                    cols = 0
                cols = (cols if cols >= 40 else 100) - 1
                sys.stderr.write("\r\033[K" + line[:cols])
                sys.stderr.flush()
                self.shown = line
            elif pct - self.last_logged >= 5:
                sys.stderr.write(f"[progress] {pct:.0f}% {text}\n")
                sys.stderr.flush()
                self.last_logged = pct

    def print_line(self, text: str):
        with self.lock:
            if self.tty and self.shown:
                sys.stderr.write("\r\033[K")
            sys.stdout.write(text)
            sys.stdout.flush()
        if self.tty:
            self.draw()

    def loop(self):
        while not self.stop.is_set():
            self.draw()
            self.stop.wait(1.0)

    def finish(self):
        self.stop.set()
        if self.tty:
            with self.lock:
                sys.stderr.write("\r\033[K")
                sys.stderr.flush()


def cmd_run(args) -> int:
    install = Path(args.install)
    meter = Meter(install)
    renderer = Renderer(meter)
    # The run can ask a question ("Continue?"); we always pass --yes, so stdin is not needed.
    proc = subprocess.Popen(args.cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1, cwd=args.cwd or None)
    meter.child_pid = proc.pid
    meter.io_base = meter.child_written()
    threading.Thread(target=renderer.loop, daemon=True).start()
    for line in proc.stdout:
        renderer.print_line(line)
    code = proc.wait()
    renderer.finish()
    if code == 0:
        sys.stderr.write(bar(100, "update applied") + "\n")
    return code


def cmd_watch(args) -> int:
    install = Path(args.install)
    meter = Meter(install)
    renderer = Renderer(meter)
    while meter.read() is not None:
        renderer.draw()
        time.sleep(1.0)
    renderer.finish()
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd_name", required=True)
    p = sub.add_parser("run"); p.add_argument("--install", required=True); p.add_argument("--cwd")
    p.add_argument("cmd", nargs=argparse.REMAINDER); p.set_defaults(fn=cmd_run)
    p = sub.add_parser("watch"); p.add_argument("--install", required=True); p.set_defaults(fn=cmd_watch)
    args = ap.parse_args()
    if getattr(args, "cmd", None) and args.cmd[:1] == ["--"]:
        args.cmd = args.cmd[1:]
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
