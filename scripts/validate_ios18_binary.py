#!/usr/bin/env python3
"""Inspect the app and embedded arm64 binaries' declared minimum iOS versions."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys


def version_tuple(value: str) -> tuple[int, ...]:
    if not isinstance(value, str) or not re.fullmatch(r"\d+(?:\.\d+){0,2}", value):
        raise ValueError(f"Invalid iOS version: {value!r}")
    return tuple(map(int, (value.split(".") + ["0", "0"])[:3]))


def minimum_versions(binary: Path) -> list[str]:
    result = subprocess.run(
        ["xcrun", "vtool", "-show-build", "-arch", "arm64", str(binary)],
        text=True, capture_output=True, check=False,
    )
    if result.returncode == 0:
        values = re.findall(r"(?m)^\s*minos\s+(\d+\.\d+(?:\.\d+)?)", result.stdout)
        if values:
            platforms = re.findall(r"(?m)^\s*platform\s+(\S+)", result.stdout)
            if platforms and any(value.upper() not in {"IOS", "2"} for value in platforms):
                raise ValueError(f"Unexpected platform in arm64 binary {binary.name}: {platforms}")
            return values
    # Older prebuilt dependencies may use LC_VERSION_MIN_IPHONEOS.
    legacy = subprocess.run(
        ["xcrun", "otool", "-l", "-arch", "arm64", str(binary)],
        text=True, capture_output=True, check=False,
    )
    if legacy.returncode == 0:
        values = re.findall(
            r"cmd LC_VERSION_MIN_IPHONEOS\s+cmdsize \d+\s+version (\d+\.\d+(?:\.\d+)?)",
            legacy.stdout,
        )
        if values:
            return values
    raise ValueError(f"Could not verify arm64 iOS minimum for {binary.name}")


def validate_app(app: Path, *, minimum_ios: str = "18.0") -> dict:
    """The app targets this release; embedded dependencies may support older iOS."""
    ceiling = version_tuple(minimum_ios)
    results = []
    problems = []
    with (app / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if info.get("MinimumOSVersion") != minimum_ios:
        problems.append(f"App MinimumOSVersion is {info.get('MinimumOSVersion')}, expected {minimum_ios}")
    candidates = [app / info["CFBundleExecutable"]]
    for extension in app.rglob("*.appex"):
        with (extension / "Info.plist").open("rb") as handle:
            extension_info = plistlib.load(handle)
        if version_tuple(extension_info.get("MinimumOSVersion", "99.0")) > ceiling:
            problems.append(f"{extension.name} requires iOS above {minimum_ios}")
        candidates.append(extension / extension_info["CFBundleExecutable"])
    candidates.extend(path for path in app.rglob("*.dylib") if path.is_file())
    for framework in app.rglob("*.framework"):
        with (framework / "Info.plist").open("rb") as handle:
            framework_info = plistlib.load(handle)
        candidates.append(framework / framework_info["CFBundleExecutable"])
    for binary in sorted(set(candidates)):
        entry = {"binary": str(binary.relative_to(app))}
        try:
            architecture = subprocess.run(
                ["xcrun", "lipo", "-archs", str(binary)],
                text=True, capture_output=True, check=False,
            )
            entry["architectures"] = architecture.stdout.split()
            if architecture.returncode != 0 or entry["architectures"] != ["arm64"]:
                problems.append(f"{entry['binary']} must contain arm64 only: {entry['architectures']}")
            entry["minimumIOS"] = minimum_versions(binary)
            if any(version_tuple(value) > ceiling for value in entry["minimumIOS"]):
                problems.append(f"{entry['binary']} requires iOS {entry['minimumIOS']}")
        except ValueError as error:
            entry["error"] = str(error)
            problems.append(str(error))
        results.append(entry)
    return {"minimumIOS": minimum_ios, "binaries": results, "problems": problems}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--minimum-ios", default="18.0", help="Target iOS release; embedded code must not require a newer release")
    args = parser.parse_args()
    try:
        report = validate_app(args.app, minimum_ios=args.minimum_ios)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        report = {"minimumIOS": args.minimum_ios, "binaries": [], "problems": [str(error)]}
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if report["problems"]:
        print("\n".join(report["problems"]), file=sys.stderr)
        return 1
    print(f"Verified iOS {args.minimum_ios} compatibility declarations in {len(report['binaries'])} arm64 binaries.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
