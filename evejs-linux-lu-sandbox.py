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
import re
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


# Owner decision (19 Dec 2026): 15,000 pilots are proven; only 20,000 is experimental. The release's own pilot-count table
# (pilotCountChoices.js, up to LU 261219.1) still marks 15,000 as experimental, so the Setup applies this list instead of
# the release's flag. LU's own Monitor keeps its wording until LU changes that table.
EXPERIMENTAL_PILOT_COUNTS = (20000,)
EXPERIMENTAL_NOTE = ("Experimental: tested on big machines only. AI pilots may react more slowly. "
                     "5,000, 10,000 and 15,000 pilots are the stable sizes.")
RELEASE_EXPERIMENTAL_SENTENCE = "Experimental: tested on big machines only. AI pilots may react more slowly."


def info_for(item: dict, value) -> dict | None:
    for row in item.get("choiceInfo") or []:
        if row.get("value") == value:
            return row
    return None


def is_experimental(item: dict, value) -> bool:
    if item.get("id") == "livingUniversePopulationSize":
        return value in EXPERIMENTAL_PILOT_COUNTS
    row = info_for(item, value)
    return bool(row and row.get("experimental"))


def info_text(item: dict, row: dict) -> str:
    """The release's line for one pilot count, with its experimental sentence only where the Setup says it applies."""
    text = str(row.get("text", ""))
    if not is_experimental(item, row.get("value")):
        text = text.replace(" " + RELEASE_EXPERIMENTAL_SENTENCE, "")
    return text


def label_for(item: dict, value) -> str:
    return fmt(value) + (" (experimental)" if is_experimental(item, value) else "")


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
            for row in item.get("choiceInfo") or []:
                print(f"    {info_text(item, row)}")
            choices = ", ".join(label_for(item, c) for c in (item["choices"] or []))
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
            if item["kind"] == "number" and is_experimental(item, value):
                print(f"  {EXPERIMENTAL_NOTE}")
                if input("  Use this experimental size anyway? [y/N] ").strip().lower() not in ("y", "yes"):
                    continue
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
            form.append("--combo-values=" + "|".join(label_for(item, c) for c in [default, *rest]))
        while True:
            out = zenity(form)
            if out is None:
                return None
            picked = {}
            for item, text in zip(numbers, out.split("|")):
                value = parse_number(re.sub(r"\s*\(.*\)\s*$", "", text))
                if value is not None and value != item["value"]:
                    picked[item["id"]] = int(value) if float(value).is_integer() else value
            risky = [i for i in numbers if i["id"] in picked and is_experimental(i, picked[i["id"]])]
            if risky:
                sure = subprocess.run(["zenity", "--question", "--title=Experimental pilot count", "--width=520",
                                       "--text=" + f"{risky[0]['label']}: {fmt(picked[risky[0]['id']])} is experimental.\n\n" + EXPERIMENTAL_NOTE
                                       + "\n\nUse it anyway?"]).returncode == 0
                if not sure:
                    continue
            changes.update(picked)
            break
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
    if args.dry and result.get("ok"):
        _c, listing, _e = run_node(args.node, "list", args.repo)
        try:
            items = {i["id"]: i for i in json.loads(listing)["items"]}
            wanted = json.loads(Path(args.choices).read_text())
            for key, value in wanted.items():
                if key in items and is_experimental(items[key], value):
                    print(f"NOTE: {items[key]['label']} {fmt(value)} is experimental. {EXPERIMENTAL_NOTE}", file=sys.stderr)
        except (ValueError, KeyError):
            pass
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
