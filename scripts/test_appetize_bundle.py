"""Guard against confusing an ARM64 iPhone binary with an ARM64 simulator build."""
import copy
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest
import zipfile

from validate_appetize_bundle import inspect, macho, validate


def binary(platform=7, minimum=26 << 16):
    return struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, 2, 1, 24, 0, 0) + struct.pack('<6I', 0x32, 24, platform, minimum, (26 << 16) | (2 << 8), 0)


def fixture():
    files = {}
    for prefix, identifier, executable in (
        ('Mixtape.app/', 'com.alexcding.mixtape', 'Mixtape'),
        ('Mixtape.app/PlugIns/MixtapeWidgets.appex/', 'com.alexcding.mixtape.widgets', 'MixtapeWidgets'),
    ):
        info = {'CFBundleIdentifier': identifier, 'CFBundleExecutable': executable,
                'CFBundleVersion': '50', 'CFBundleShortVersionString': '1.0.42',
                'MinimumOSVersion': '26.0', 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
                'DTPlatformName': 'iphonesimulator'}
        files[prefix + 'Info.plist'] = plistlib.dumps(info)
        files[prefix + executable] = binary()
    files['Mixtape.app/Frameworks/MobileVLCKit.framework/MobileVLCKit'] = binary(minimum=14 << 16)
    return files, {name: 0o100755 for name in files}


def universal(arm=None, intel=None):
    arm = binary() if arm is None else arm
    intel = bytearray(binary()) if intel is None else bytearray(intel)
    struct.pack_into('<II', intel, 4, 0x01000007, 3)
    first, second = 64, 64 + len(arm)
    header = struct.pack('>II', 0xCAFEBABE, 2)
    header += struct.pack('>5I', 0x0100000C, 0, first, len(arm), 0)
    header += struct.pack('>5I', 0x01000007, 3, second, len(intel), 0)
    return header.ljust(first, b'\0') + arm + bytes(intel)


class AppetizeTests(unittest.TestCase):
    def test_file_only_zip_is_rejected_despite_valid_simulator_contents(self):
        files, modes = fixture()
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'upload.zip'
            with zipfile.ZipFile(path, 'w') as archive:
                for name, data in files.items():
                    entry = zipfile.ZipInfo(name)
                    entry.external_attr = modes[name] << 16
                    archive.writestr(entry, data)
            with self.assertRaisesRegex(ValueError, 'explicit Mixtape.app/'):
                inspect(path)

    def test_recursive_zip_preserves_discoverable_app_directory(self):
        files, modes = fixture()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name, data in files.items():
                item = root / name
                item.parent.mkdir(parents=True, exist_ok=True)
                item.write_bytes(data)
            # Set fixture executable bits in the ZIP even on Windows, where
            # chmod cannot supply Unix executable permissions.
            path = root / 'upload.zip'
            app = root / 'Mixtape.app'
            with zipfile.ZipFile(path, 'w') as archive:
                archive.write(app, app.name)
                for item in sorted(app.rglob('*')):
                    name = item.relative_to(root).as_posix()
                    if item.is_dir():
                        archive.write(item, name)
                    else:
                        entry = zipfile.ZipInfo(name)
                        entry.external_attr = modes[name] << 16
                        archive.writestr(entry, item.read_bytes())
            self.assertEqual(len(inspect(path)['binaries']), 3)

    def test_arm64_simulator_is_accepted(self):
        self.assertEqual(macho(binary())['platform'], 7)

    def test_same_cpu_but_iphone_platform_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'platform 7'):
            macho(binary(platform=2))

    def test_newer_runtime_requirement_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'newer runtime'):
            macho(binary(minimum=(26 << 16) | (1 << 8)))

    def test_complete_real_app_metadata_is_accepted(self):
        files, modes = fixture()
        self.assertEqual(len(validate(files, modes)['binaries']), 3)

    def test_device_framework_cannot_hide_inside_simulator_app(self):
        files, modes = fixture()
        files['Mixtape.app/Frameworks/MobileVLCKit.framework/MobileVLCKit'] = binary(platform=2)
        with self.assertRaisesRegex(ValueError, 'platform 7'):
            validate(files, modes)

    def test_payload_wrapper_is_rejected(self):
        files, modes = fixture()
        with self.assertRaisesRegex(ValueError, 'directly'):
            validate({'Payload/' + k: v for k, v in files.items()}, modes)

    def test_executable_permissions_are_required(self):
        files, modes = fixture()
        modes['Mixtape.app/Mixtape'] = 0o100644
        with self.assertRaisesRegex(ValueError, 'permission'):
            validate(files, modes)

    def test_device_metadata_is_rejected(self):
        files, modes = fixture()
        p = 'Mixtape.app/Info.plist'
        info = plistlib.loads(files[p])
        info['CFBundleSupportedPlatforms'] = ['iPhoneOS']
        files[p] = plistlib.dumps(info)
        with self.assertRaisesRegex(ValueError, 'Simulator bundle metadata'):
            validate(files, modes)

    def test_universal_simulator_is_accepted(self):
        self.assertEqual(macho(universal())['architectures'], ['arm64', 'x86_64'])

    def test_device_slice_cannot_hide_inside_universal_simulator(self):
        with self.assertRaisesRegex(ValueError, 'platform 7'):
            macho(universal(arm=binary(platform=2)))

    def test_universal_package_requires_both_architectures(self):
        files, modes = fixture()
        with self.assertRaisesRegex(ValueError, 'required simulator architecture'):
            validate(files, modes, universal=True)

    def test_legacy_intel_simulator_is_recognized_from_its_cpu(self):
        intel = struct.pack('<8I', 0xFEEDFACF, 0x01000007, 3, 6, 1, 16, 0, 0)
        intel += struct.pack('<4I', 0x25, 16, 9 << 16, 14 << 16)
        self.assertEqual(macho(intel)['platform'], 7)


if __name__ == '__main__':
    unittest.main()
