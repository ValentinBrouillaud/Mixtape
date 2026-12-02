"""Guard against confusing an ARM64 iPhone binary with an ARM64 simulator build."""
import copy
import plistlib
import struct
import unittest

from validate_appetize_bundle import macho, validate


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


class AppetizeTests(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main()
