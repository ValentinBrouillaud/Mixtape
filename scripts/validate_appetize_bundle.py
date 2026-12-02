#!/usr/bin/env python3
"""Validate the real v42 ARM64 simulator app, either as a bundle or upload ZIP."""
from __future__ import annotations

import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import stat
import struct
import zipfile


def version(value: str) -> tuple[int, int, int]:
    parts = [int(x) for x in value.split(".")]
    return tuple((parts + [0, 0])[:3])


def macho(data: bytes) -> dict:
    formats = {bytes.fromhex('cafebabe'): ('>', False), bytes.fromhex('bebafeca'): ('<', False),
               bytes.fromhex('cafebabf'): ('>', True), bytes.fromhex('bfbafeca'): ('<', True)}
    if data[:4] in formats:
        endian, wide = formats[data[:4]]
        count = struct.unpack_from(endian + 'I', data, 4)[0]
        stride = 32 if wide else 20
        end = 8 + count * stride
        if not 1 <= count <= 32 or end > len(data):
            raise ValueError('Invalid universal architecture table')
        slices, regions = [], []
        for index in range(count):
            row = struct.unpack_from(endian + ('IIQQII' if wide else 'IIIII'), data, 8 + index * stride)
            cpu, subtype, offset, length = row[:4]
            if offset < end or length < 32 or offset + length > len(data) or any(offset < b and a < offset + length for a, b in regions):
                raise ValueError('Invalid or overlapping universal slice')
            regions.append((offset, offset + length))
            part = data[offset:offset + length]
            if part[:4] != bytes.fromhex('cffaedfe') or struct.unpack_from('<II', part, 4) != (cpu, subtype):
                raise ValueError('Universal slice metadata does not match its header')
            slices.append(macho(part))
        architectures = [s['architectures'][0] for s in slices]
        if len(set(architectures)) != len(architectures):
            raise ValueError('Duplicate universal architecture')
        return {'architectures': sorted(architectures), 'platform': 7,
                'minimumIOS': max((s['minimumIOS'] for s in slices), key=version), 'slices': slices}
    if len(data) < 32 or data[:4] != bytes.fromhex("cffaedfe"):
        raise ValueError("Expected a thin 64-bit Mach-O")
    cpu, subtype = struct.unpack_from("<II", data, 4)
    architectures = {(0x0100000C, 0): 'arm64', (0x01000007, 3): 'x86_64'}
    if (cpu, subtype) not in architectures:
        raise ValueError("Expected generic arm64 or x86_64 simulator code")
    count, total = struct.unpack_from("<II", data, 16)
    if total > len(data) - 32 or count > total // 8:
        raise ValueError("Invalid Mach-O load command table")
    platforms = []
    legacy = []
    offset = 32
    for _ in range(count):
        command, size = struct.unpack_from("<II", data, offset)
        if size < 8 or offset + size > 32 + total:
            raise ValueError("Truncated Mach-O load command")
        if command == 0x32:
            if size < 24:
                raise ValueError("Truncated LC_BUILD_VERSION")
            platform, minimum, sdk = struct.unpack_from("<III", data, offset + 8)
            unpack = lambda n: f"{n >> 16}.{(n >> 8) & 255}.{n & 255}"
            platforms.append({"platform": platform, "minimumIOS": unpack(minimum), "sdk": unpack(sdk)})
        if command == 0x25 and size == 16 and cpu == 0x01000007:
            minimum, sdk = struct.unpack_from('<II', data, offset + 8)
            unpack = lambda n: f"{n >> 16}.{(n >> 8) & 255}.{n & 255}"
            legacy.append({'platform': 7, 'minimumIOS': unpack(minimum), 'sdk': unpack(sdk),
                           'platformInference': 'Legacy iPhoneOS load command with x86_64 CPU is simulator-only'})
        offset += size
    if not platforms:
        platforms = legacy
    if offset != 32 + total or len(platforms) != 1:
        raise ValueError("Expected exactly one platform declaration")
    result = platforms[0]
    if result["platform"] != 7:
        raise ValueError(f"Expected iOS Simulator platform 7, got {result['platform']}")
    if version(result["minimumIOS"]) > (26, 0, 0):
        raise ValueError("Binary requires a newer runtime than iOS 26.0")
    return {"architectures": [architectures[(cpu, subtype)]], **result}


def validate(files: dict[str, bytes], modes: dict[str, int], *, universal: bool = False) -> dict:
    if not files or any(PurePosixPath(name).is_absolute() or ".." in PurePosixPath(name).parts for name in files):
        raise ValueError("Invalid archive paths")
    if {PurePosixPath(name).parts[0] for name in files} != {"Mixtape.app"}:
        raise ValueError("The upload ZIP must contain Mixtape.app directly, without Payload or an outer ZIP")
    host = "Mixtape.app/"
    widget = host + "PlugIns/MixtapeWidgets.appex/"
    bundles = []
    for prefix, identifier in ((host, "com.alexcding.mixtape"), (widget, "com.alexcding.mixtape.widgets")):
        info = plistlib.loads(files[prefix + "Info.plist"])
        if info.get("CFBundleIdentifier") != identifier:
            raise ValueError("Unexpected application identifier")
        if info.get("CFBundleShortVersionString") != "1.0.42" or str(info.get("CFBundleVersion")) != "50":
            raise ValueError("Expected v42/build 50")
        if info.get("MinimumOSVersion") != "26.0" or info.get("CFBundleSupportedPlatforms") != ["iPhoneSimulator"]:
            raise ValueError("Expected iOS 26.0 Simulator bundle metadata")
        if info.get("DTPlatformName") != "iphonesimulator":
            raise ValueError("Bundle was not built with the Simulator platform")
        executable = info["CFBundleExecutable"]
        if not isinstance(executable, str) or PurePosixPath(executable).name != executable:
            raise ValueError("Invalid executable name")
        name = prefix + executable
        macho(files[name])
        if not modes[name] & stat.S_IXUSR:
            raise ValueError("Executable permission is missing")
        bundles.append({"identifier": identifier, "version": "1.0.42", "build": "50", "minimumIOS": "26.0"})
    binaries = []
    magic = {bytes.fromhex(x) for x in ("cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}
    for name, data in sorted(files.items()):
        if name.endswith("embedded.mobileprovision") or name.endswith(".debug.dylib"):
            raise ValueError("Device provisioning or a debug trampoline is included")
        if data[:4] in magic:
            row = macho(data)
            required = {'arm64', 'x86_64'} if universal else {'arm64'}
            if not required.issubset(row['architectures']):
                raise ValueError('Binary lacks a required simulator architecture: ' + name)
            binaries.append({"file": name, **row})
    if not any(row["file"].endswith("MobileVLCKit.framework/MobileVLCKit") for row in binaries):
        raise ValueError("MobileVLCKit simulator framework is missing")
    return {"validated": True, "format": "Appetize iOS Simulator .app ZIP", "minimumIOS": "26.0",
            "architecture": "arm64+x86_64" if universal else "arm64", "platform": "iOS Simulator", "bundles": bundles,
            "binaries": binaries, "fileCount": len(files), "appleProvisioningRequired": False}


def inspect(path: Path, *, universal: bool = False) -> dict:
    files, modes = {}, {}
    if path.is_dir():
        root = path.resolve()
        if root.name != "Mixtape.app":
            raise ValueError("Expected Mixtape.app")
        for item in root.rglob("*"):
            if item.is_file():
                if not item.resolve().is_relative_to(root):
                    raise ValueError("Bundle file escapes the app directory")
                name = "Mixtape.app/" + item.relative_to(root).as_posix()
                files[name], modes[name] = item.read_bytes(), item.stat().st_mode
    else:
        with zipfile.ZipFile(path) as archive:
            if archive.testzip() is not None:
                raise ValueError("ZIP CRC check failed")
            roots = [entry for entry in archive.infolist() if entry.filename == "Mixtape.app/"]
            if len(roots) != 1 or not roots[0].is_dir():
                raise ValueError("The upload ZIP needs an explicit Mixtape.app/ directory entry for app discovery")
            for entry in archive.infolist():
                if entry.is_dir():
                    continue
                if entry.filename in files:
                    raise ValueError("Duplicate ZIP entry")
                files[entry.filename], modes[entry.filename] = archive.read(entry), entry.external_attr >> 16
    return validate(files, modes, universal=universal)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--universal", action='store_true')
    args = parser.parse_args()
    report = inspect(args.bundle, universal=args.universal)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"Validated {len(report['binaries'])} ARM64 iOS Simulator binaries in the real v42 app.")


if __name__ == "__main__":
    main()
