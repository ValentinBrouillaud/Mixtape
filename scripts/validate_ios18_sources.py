#!/usr/bin/env python3
"""Check persisted iOS 18 project prerequisites; this does not compile Swift."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET


REQUIRED_SOURCES = (
    "App/MixtapeApp.swift",
    "Services/Player/YTMusicNativePlayer.swift",
    "Services/Player/NativePlayerSession.swift",
    "Services/Player/HTTPAudioRangeClient.swift",
    "Services/Player/HTTPAudioResourceLoader.swift",
    "Services/Player/MixtapeHTTPAudioTransfer.swift",
    "Services/Player/StreamFetcher.swift",
    "Services/Player/HTTPAudioRangeClient.swift",
    "Services/Player/HTTPAudioResourceLoader.swift",
    "Services/Player/MixtapeHTTPAudioTransfer.swift",
    "Services/Download/DownloadManager.swift",
    "Utilities/MixtapeIOS18Compat.swift",
    "SharedWidgets/MixtapeWidgetPlayback.swift",
    "SharedWidgets/MixtapeWidgetPlaybackIntent.swift",
    "SharedWidgets/MixtapeAppearance.swift",
    "Services/History/MixtapeWidgetPlaybackHost.swift",
)


def check_sources(root: Path, *, minimum_ios: str = "18.0", require_compat: bool = True) -> dict:
    project = root / "Mixtape.xcodeproj/project.pbxproj"
    source = project.read_text(encoding="utf-8")
    section = source.split("/* Begin XCBuildConfiguration section */", 1)[1].split(
        "/* End XCBuildConfiguration section */", 1
    )[0]
    blocks = re.split(r"(?m)^\t\t[A-F0-9]{24} /\* [^\n]+ \*/ = \{", section)[1:]
    app_configs = [block for block in blocks if re.search(r'PRODUCT_BUNDLE_IDENTIFIER = "?com\.alexcding\.mixtape"?;', block)]
    if len(app_configs) != 2:
        raise ValueError(f"Expected two Mixtape app configurations; found {len(app_configs)}")
    configurations = []
    for block in app_configs:
        name = re.search(r"(?m)^\s*name = (\w+);", block)
        if not name:
            raise ValueError("App configuration has no name")
        name = name.group(1)
        minima = re.findall(r"(?m)^\s*IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);", block)
        if minima != [minimum_ios]:
            raise ValueError(f"{name}: expected iOS {minimum_ios} deployment target, found {minima}")
        conditions = re.findall(r"(?m)^\s*SWIFT_ACTIVE_COMPILATION_CONDITIONS = ([^;]+);", block)
        if len(conditions) != 1:
            raise ValueError(f"{name}: expected one compilation condition declaration")
        has_compat = "IOS18_COMPAT" in conditions[0].replace('"', "").split()
        if has_compat != require_compat:
            raise ValueError(f"{name}: IOS18_COMPAT must be {'present' if require_compat else 'absent'}")
        if "MIXTAPE_HOST_APP" not in conditions[0].replace('"', "").split():
            raise ValueError(f"{name}: audio widget actions must route to the host player")
        configurations.append(name)
    if sorted(configurations) != ["Debug", "Release"]:
        raise ValueError(f"Expected Debug and Release app configurations, found {configurations}")

    widget_configs = [block for block in blocks if "com.alexcding.mixtape.widgets" in block]
    if len(widget_configs) != 2 or any("MIXTAPE_HOST_APP" in block for block in widget_configs):
        raise ValueError("Widget configurations must include the shared intent without host-only player code")
    widget_names = []
    for block in widget_configs:
        name = re.search(r"(?m)^\s*name = (\w+);", block)
        if not name:
            raise ValueError("Widget configuration has no name")
        widget_names.append(name.group(1))
        minima = re.findall(r"(?m)^\s*IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);", block)
        if minima != [minimum_ios]:
            raise ValueError(f"Widget {name.group(1)}: expected iOS {minimum_ios}, found {minima}")
        conditions = re.findall(r"(?m)^\s*SWIFT_ACTIVE_COMPILATION_CONDITIONS = ([^;]+);", block)
        if len(conditions) != 1 or ("IOS18_COMPAT" in conditions[0].replace('"', "").split()) != require_compat:
            raise ValueError(f"Widget {name.group(1)}: IOS18_COMPAT must be {'present' if require_compat else 'absent'}")
    if sorted(widget_names) != ["Debug", "Release"]:
        raise ValueError(f"Expected Debug and Release widget configurations, found {widget_names}")

    for relative in REQUIRED_SOURCES:
        path = root / relative
        if not path.is_file() or not path.read_text(encoding="utf-8").strip():
            raise ValueError(f"Required source file missing or empty: {relative}")
    for folder in ("Services", "Player", "Utilities"):
        if not re.search(rf"isa = PBXFileSystemSynchronizedRootGroup;\s*path = {folder};", source):
            raise ValueError(f"Expected Xcode synchronized source group: {folder}")
    ET.parse(root / "Mixtape.xcodeproj/xcshareddata/xcschemes/Mixtape.xcscheme")
    with (root / "Resources/Mixtape-Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if "audio" not in info.get("UIBackgroundModes", []):
        raise ValueError("Info.plist is missing the audio background mode")
    for relative in ("Cartfile", "Cartfile.resolved"):
        if not (root / relative).is_file():
            raise ValueError(f"Missing dependency declaration: {relative}")
    return {
        "kind": "static source prerequisites",
        "configurations": configurations,
        "minimumIOS": minimum_ios,
        "IOS18_COMPAT": require_compat,
        "requiredSources": list(REQUIRED_SOURCES),
        "backgroundAudioDeclared": True,
        "widgetPlaybackHostRouting": True,
    }


def check_build_settings(path: Path, *, minimum_ios: str = "18.0", require_compat: bool = True,
                         target_name: str = "Mixtape", required_sdk: str | None = None) -> dict:
    settings = json.loads(path.read_text(encoding="utf-8"))
    targets = [entry["buildSettings"] for entry in settings if entry.get("target") == target_name]
    if len(targets) != 1:
        raise ValueError(f"Expected one {target_name} target in effective build settings; found {len(targets)}")
    target = targets[0]
    if target.get("IPHONEOS_DEPLOYMENT_TARGET") != minimum_ios:
        raise ValueError(f"Effective {target_name} IPHONEOS_DEPLOYMENT_TARGET must be {minimum_ios}")
    conditions = target.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split()
    if ("IOS18_COMPAT" in conditions) != require_compat:
        raise ValueError(f"Effective {target_name} IOS18_COMPAT must be {'present' if require_compat else 'absent'}")
    is_host = target_name == "Mixtape"
    if ("MIXTAPE_HOST_APP" in conditions) != is_host:
        raise ValueError(f"Effective {target_name} settings have incorrect widget audio host routing")
    if required_sdk is not None and target.get("SDK_NAME") != f"iphoneos{required_sdk}":
        raise ValueError(f"Effective {target_name} SDK_NAME must be iphoneos{required_sdk}, found {target.get('SDK_NAME')}")
    return {"minimumIOS": minimum_ios, "IOS18_COMPAT": require_compat, "MIXTAPE_HOST_APP": is_host,
            "target": target_name, "SDK": target.get("SDK_NAME"), "configuration": target.get("CONFIGURATION")}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--build-settings", type=Path, help="Optional xcodebuild -showBuildSettings -json output")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    try:
        report = check_sources(args.root.resolve())
        if args.build_settings:
            report["effectiveBuildSettings"] = check_build_settings(args.build_settings)
        if args.report:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    except (OSError, ValueError, IndexError, ET.ParseError, plistlib.InvalidFileException) as error:
        print(f"iOS 18 source validation failed: {error}", file=sys.stderr)
        return 1
    print("iOS 18 source prerequisites passed. Swift compilation and playback are not checked here.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
