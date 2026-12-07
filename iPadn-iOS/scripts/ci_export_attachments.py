#!/usr/bin/env python3
"""Export the screenshots and text attachments of chosen tests from an
.xcresult into a flat folder with readable names, for the CI artefact.

    ci_export_attachments.py RESULT.xcresult OUT_DIR [--failures FILE] [--keep NAME ...]

Keeps attachments of every test listed in FILE (one `Class/test` per line, as
written by ci_run_tests.sh) and of every test whose name contains a --keep
string. Screen recordings are dropped (tens of MB each); PNG and text stay.
"""
import argparse
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("result")
    parser.add_argument("out")
    parser.add_argument("--failures")
    parser.add_argument("--keep", action="append", default=[])
    args = parser.parse_args()

    wanted = list(args.keep)
    if args.failures and pathlib.Path(args.failures).exists():
        for line in pathlib.Path(args.failures).read_text().splitlines():
            line = line.strip()
            if line:
                wanted.append(line.split(".")[-1].split("/")[-1])
    if not wanted:
        print("nothing to export")
        return 0

    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as raw:
        run = subprocess.run(["xcrun", "xcresulttool", "export", "attachments",
                              "--path", args.result, "--output-path", raw],
                             capture_output=True, text=True)
        if run.returncode != 0:
            print("xcresulttool failed:", run.stderr[-500:])
            return 0
        manifest = json.loads((pathlib.Path(raw) / "manifest.json").read_text())
        kept = 0
        for test in manifest:
            ident = test.get("testIdentifier", "")
            if not any(w in ident for w in wanted):
                continue
            prefix = re.sub(r"[^A-Za-z0-9_]+", "_", ident.split("/")[-1].replace("()", ""))
            for item in test.get("attachments", []):
                src = pathlib.Path(raw) / item["exportedFileName"]
                if src.suffix.lower() == ".mp4" or not src.exists():
                    continue
                name = re.sub(r"_0_[0-9A-F-]{36}", "", item.get("suggestedHumanReadableName", src.name))
                name = re.sub(r"[^\w.\-]+", "_", name)
                if not pathlib.Path(name).suffix:
                    name += src.suffix or ".bin"
                target = out / f"{prefix}__{name}"
                n = 1
                while target.exists():
                    n += 1
                    target = out / f"{prefix}__{pathlib.Path(name).stem}-{n}{pathlib.Path(name).suffix}"
                shutil.copy(src, target)
                kept += 1
        print(f"exported {kept} attachments for {wanted}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
