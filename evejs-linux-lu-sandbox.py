#!/usr/bin/env python3
"""Asks the player for the LU Sandbox options of a new world (zenity dialogs or terminal prompts).

  choose --node NODE --repo FOLDER --ui zenity|text --out FILE.json
      Reads the options from the release (evejs-linux-lu-sandbox.js list), asks, and writes
      {"<id>": value, ...} for the values that differ from the defaults.
  apply  --node NODE --repo FOLDER --choices FILE.json
      Saves them through the release's own config manager (evejs-linux-lu-sandbox.js apply).
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

HELPER = Path(__file__).resolve().parent / "evejs-linux-lu-sandbox.js"


def run_node(node: str, command: str, repo: str, *extra: str) -> tuple[int, str, str]:
    proc = subprocess.run([node, str(HELPER), command, "--repo", repo, *extra], capture_output=True, text=True)
    return proc.returncode, proc.stdout, proc.stderr


def fmt(value) -> str:
    if isinstance(value, bool):
        return "On" if value else "Off"
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    return f"{value:,}" if isinstance(value, (int, float)) else str(value)


def number_ok(item: dict, value: float) -> str | None:
    if item.get("choicesOnly") and value not in item["choices"]:
        return "choose one of: " + ", ".join(fmt(c) for c in item["choices"])
    lo, hi = item.get("minimum"), item.get("maximum")
    if item.get("integer") and int(value) != value:
        return "whole numbers only"
    if lo is not None and value < lo:
        return f"at least {fmt(lo)}"
    if hi is not None and value > hi:
        return f"at most {fmt(hi)}"
    return None


def parse_number(text: str):
    try:
        return float(text.replace(",", "").replace("_", ""))
    except ValueError:
        return None


def ask_text(items: list[dict]) -> dict:
    changes: dict = {}
    group = None
    print("\nLiving Universe Sandbox options (press Enter to keep the value shown in brackets).")
    for item in items:
        if item["locked"]:
            continue
        if item["group"] != group:
            group = item["group"]
            print(f"\n== {group} ==")
        default = item["value"]
        print(f"\n{item['label']}  [{fmt(default)}]")
        if item.get("note"):
            print(f"  {item['note']}")
        if item.get("applies"):
            print(f"  {item['applies']}")
        if item["kind"] == "boolean":
            prompt = "  on / off: "
        else:
            choices = ", ".join(fmt(c) for c in (item["choices"] or []))
            prompt = f"  choices: {choices}" + ("" if item.get("choicesOnly") else " (or any value from "
                     f"{fmt(item['minimum'])} to {fmt(item['maximum'])})") + ": "
        while True:
            answer = input(prompt).strip().lower()
            if not answer:
                break
            if item["kind"] == "boolean":
                if answer in ("on", "yes", "y", "true", "1"):
                    value = True
                elif answer in ("off", "no", "n", "false", "0"):
                    value = False
                else:
                    print("  Type on or off.")
                    continue
            else:
                value = parse_number(answer)
                if value is None:
                    print("  Type a number.")
                    continue
                problem = number_ok(item, value)
                if problem:
                    print(f"  Not allowed: {problem}.")
                    continue
                if item.get("integer") or float(value).is_integer():
                    value = int(value)
            if value != default:
                changes[item["id"]] = value
            break
    return changes


def zenity(args: list[str]) -> str | None:
    proc = subprocess.run(["zenity", *args], capture_output=True, text=True)
    return proc.stdout.rstrip("\n") if proc.returncode == 0 else None


def ask_zenity(items: list[dict]) -> dict | None:
    changes: dict = {}
    free = [i for i in items if not i["locked"]]
    numbers = [i for i in free if i["kind"] == "number"]
    flags = [i for i in free if i["kind"] == "boolean"]
    if numbers:
        form = ["--forms", "--title=Living Universe Sandbox options", "--width=700", "--separator=|",
                "--text=Pick a value for each option (the first entry is the default of the release)."]
        for item in numbers:
            default = item["value"]
            rest = [c for c in (item["choices"] or []) if c != default]
            form.append(f"--add-combo={item['label']}" + (f" ({item['unit']})" if item.get("unit") else ""))
            form.append("--combo-values=" + "|".join(fmt(c) for c in [default, *rest]))
        out = zenity(form)
        if out is None:
            return None
        for item, text in zip(numbers, out.split("|")):
            value = parse_number(text)
            if value is not None and value != item["value"]:
                changes[item["id"]] = int(value) if float(value).is_integer() else value
    if flags:
        rows: list[str] = []
        for item in flags:
            rows += ["TRUE" if item["value"] else "FALSE", item["group"], item["label"], item.get("note", "")]
        out = zenity(["--list", "--checklist", "--title=Living Universe Sandbox options", "--width=1100", "--height=520",
                      "--text=Tick what should be ON in the new world.", "--column=On", "--column=Group",
                      "--column=Option", "--column=What it does", "--print-column=3", "--separator=|", *rows])
        if out is None:
            return None
        on = set(out.split("|")) if out else set()
        for item in flags:
            value = item["label"] in on
            if value != item["value"]:
                changes[item["id"]] = value
    return changes


def cmd_choose(args) -> int:
    code, out, err = run_node(args.node, "list", args.repo)
    if code != 0:
        print(err or out, file=sys.stderr)
        return 1
    items = json.loads(out)["items"]
    changes = ask_zenity(items) if args.ui == "zenity" else ask_text(items)
    if changes is None:
        return 3  # cancelled
    Path(args.out).write_text(json.dumps(changes, indent=2) + "\n")
    return 0


def cmd_apply(args) -> int:
    code, out, err = run_node(args.node, "apply", args.repo, "--choices", args.choices, *(["--dry"] if args.dry else []))
    try:
        result = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        print(err or out, file=sys.stderr)
        return 1
    for entry in result.get("applied", []):
        if not args.dry:
            print(f"  set {entry['id']} = {fmt(entry['value'])}")
    for entry in result.get("refused", []):
        print(f"  REFUSED {entry['id']}: {entry['error']}", file=sys.stderr)
    return 0 if result.get("ok") else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("choose")
    p.add_argument("--node", required=True); p.add_argument("--repo", required=True)
    p.add_argument("--ui", choices=["zenity", "text"], default="text"); p.add_argument("--out", required=True)
    p.set_defaults(fn=cmd_choose)
    p = sub.add_parser("apply")
    p.add_argument("--node", required=True); p.add_argument("--repo", required=True); p.add_argument("--choices", required=True); p.add_argument("--dry", action="store_true")
    p.set_defaults(fn=cmd_apply)
    args = ap.parse_args()
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
