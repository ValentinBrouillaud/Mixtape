#!/usr/bin/env python3
"""Validate the native iOS 26 profile using the common project checks."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import sys
import xml.etree.ElementTree as ET

from validate_ios18_sources import check_build_settings, check_sources


MINIMUM_IOS = "26.0"
SDK_VERSION = "26.2"
XCODE_VERSION = "26.2"
NATIVE_SOURCES = (
    "Services/AI/FoundationModelsService.swift",
    "Utilities/IntelligenceModifier.swift",
    "Views/CommandBarView.swift",
    "Services/Backup/MixtapeBackupService.swift",
    "Models/MixtapeTimedLyrics.swift",
)


def check_native_sources(root: Path) -> dict:
    report = check_sources(root, minimum_ios=MINIMUM_IOS, require_compat=False)
    for relative in NATIVE_SOURCES:
        path = root / relative
        if not path.is_file() or not path.read_text(encoding="utf-8").strip():
            raise ValueError(f"Required native/v41 source missing or empty: {relative}")
    report["profile"] = "native-ios26"
    report["nativeSources"] = list(NATIVE_SOURCES)
    return report


def check_native_settings(path: Path, *, target_name: str = "Mixtape") -> dict:
    return check_build_settings(path, minimum_ios=MINIMUM_IOS, require_compat=False,
                                target_name=target_name, required_sdk=SDK_VERSION)


def check_xcode_version(path: Path) -> dict:
    lines = path.read_text(encoding="utf-8").splitlines()
    if f"Xcode {XCODE_VERSION}" not in lines:
        raise ValueError(f"Expected Xcode {XCODE_VERSION} in compiler version report")
    return {"version": XCODE_VERSION, "build": next((line for line in lines if line.startswith("Build version ")), None)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--build-settings", type=Path)
    parser.add_argument("--widget-build-settings", type=Path)
    parser.add_argument("--xcode-version", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    try:
        report = check_native_sources(args.root.resolve())
        if args.build_settings:
            report["effectiveBuildSettings"] = check_native_settings(args.build_settings)
        if args.widget_build_settings:
            report["effectiveWidgetBuildSettings"] = check_native_settings(args.widget_build_settings, target_name="MixtapeWidgets")
        if args.xcode_version:
            report["xcode"] = check_xcode_version(args.xcode_version)
        if args.report:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    except (OSError, ValueError, IndexError, KeyError, ET.ParseError, plistlib.InvalidFileException) as error:
        print(f"iOS 26 source validation failed: {error}", file=sys.stderr)
        return 1
    print("Native iOS 26 source prerequisites passed. Runtime AI availability and playback require separate checks.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
