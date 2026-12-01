"""Regression checks for the native iOS 26 target and retained signing safeguards."""

from __future__ import annotations

import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from validate_ios18_binary import minimum_versions, validate_app, version_tuple
from validate_ios18_sources import REQUIRED_SOURCES, check_build_settings, check_sources
from validate_ios26_sources import NATIVE_SOURCES, check_native_settings, check_native_sources, check_xcode_version
from validate_widget_signing import HOST_BUNDLE_ID, WIDGET_BUNDLE_ID, metadata_problems


PROJECT_ROOT = Path(__file__).resolve().parents[1]


class NativeSourceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="mixtape-ios26-source-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.project = self.root / "Mixtape.xcodeproj/project.pbxproj"
        self.project.parent.mkdir(parents=True)
        original = (PROJECT_ROOT / "Mixtape.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        native = re.sub(r"IPHONEOS_DEPLOYMENT_TARGET = [^;]+;", "IPHONEOS_DEPLOYMENT_TARGET = 26.0;", original)
        native = native.replace(" IOS18_COMPAT", "")
        self.project.write_text(native, encoding="utf-8")
        for relative in set(REQUIRED_SOURCES) | set(NATIVE_SOURCES):
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("// A persisted source prerequisite.\n", encoding="utf-8")
        scheme = self.root / "Mixtape.xcodeproj/xcshareddata/xcschemes/Mixtape.xcscheme"
        scheme.parent.mkdir(parents=True)
        scheme.write_text("<Scheme />", encoding="utf-8")
        info = self.root / "Resources/Mixtape-Info.plist"
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps({"UIBackgroundModes": ["audio"]}))
        for name in ("Cartfile", "Cartfile.resolved"):
            (self.root / name).write_text("binary declaration\n", encoding="utf-8")

    def test_native_app_and_widget_profile_is_accepted(self):
        report = check_native_sources(self.root)
        self.assertEqual(report["minimumIOS"], "26.0")
        self.assertFalse(report["IOS18_COMPAT"])
        self.assertTrue(report["widgetPlaybackHostRouting"])

    def test_widget_left_at_the_old_minimum_is_rejected(self):
        source = self.project.read_text(encoding="utf-8")
        widget = source.index("PRODUCT_BUNDLE_IDENTIFIER = com.alexcding.mixtape.widgets;")
        minimum = source.rfind("IPHONEOS_DEPLOYMENT_TARGET = 26.0;", 0, widget)
        self.assertGreaterEqual(minimum, 0)
        source = source[:minimum] + source[minimum:].replace("IPHONEOS_DEPLOYMENT_TARGET = 26.0;", "IPHONEOS_DEPLOYMENT_TARGET = 18.0;", 1)
        self.project.write_text(source, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "Widget.*26.0"):
            check_native_sources(self.root)

    def test_a_retained_compatibility_flag_is_rejected(self):
        source = self.project.read_text(encoding="utf-8").replace("MIXTAPE_HOST_APP", "IOS18_COMPAT MIXTAPE_HOST_APP", 1)
        self.project.write_text(source, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "IOS18_COMPAT"):
            check_native_sources(self.root)

    def test_missing_host_routing_flag_is_rejected(self):
        source = self.project.read_text(encoding="utf-8").replace(" MIXTAPE_HOST_APP", "", 1)
        self.project.write_text(source, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "host player"):
            check_native_sources(self.root)

    def test_widget_cannot_compile_host_only_player_code(self):
        source = self.project.read_text(encoding="utf-8")
        widget = source.index("PRODUCT_BUNDLE_IDENTIFIER = com.alexcding.mixtape.widgets;")
        position = source.index("SWIFT_ACTIVE_COMPILATION_CONDITIONS", widget)
        end = source.index(";", position)
        declaration = source[position:end]
        source = source[:position] + declaration.replace('$(inherited)', '$(inherited) MIXTAPE_HOST_APP') + source[end:]
        self.project.write_text(source, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "host-only"):
            check_native_sources(self.root)

    def test_native_model_service_must_be_present(self):
        (self.root / "Services/AI/FoundationModelsService.swift").unlink()
        with self.assertRaisesRegex(ValueError, "FoundationModelsService"):
            check_native_sources(self.root)

    def test_default_source_profile_still_accepts_ios18(self):
        source = self.project.read_text(encoding="utf-8").replace("IPHONEOS_DEPLOYMENT_TARGET = 26.0;", "IPHONEOS_DEPLOYMENT_TARGET = 18.0;")
        source = source.replace('$(inherited)', '$(inherited) IOS18_COMPAT')
        self.project.write_text(source, encoding="utf-8")
        report = check_sources(self.root)
        self.assertEqual(report["minimumIOS"], "18.0")
        self.assertTrue(report["IOS18_COMPAT"])


class EffectiveSettingsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="mixtape-ios26-settings-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.path = Path(self.temporary.name) / "settings.json"

    def write(self, *, target="Mixtape", minimum="26.0", conditions="DEBUG MIXTAPE_HOST_APP", sdk="iphoneos26.2"):
        self.path.write_text(json.dumps([{"target": target, "buildSettings": {
            "IPHONEOS_DEPLOYMENT_TARGET": minimum,
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": conditions,
            "SDK_NAME": sdk, "CONFIGURATION": "Debug",
        }}]), encoding="utf-8")

    def test_effective_device_sdk_and_host_conditions(self):
        self.write()
        report = check_native_settings(self.path)
        self.assertEqual(report["SDK"], "iphoneos26.2")
        self.assertTrue(report["MIXTAPE_HOST_APP"])
        self.write(target="MixtapeWidgets", conditions="DEBUG")
        self.assertFalse(check_native_settings(self.path, target_name="MixtapeWidgets")["MIXTAPE_HOST_APP"])

    def test_inherited_legacy_flag_and_widget_host_flag_are_rejected(self):
        self.write(conditions="DEBUG IOS18_COMPAT MIXTAPE_HOST_APP")
        with self.assertRaisesRegex(ValueError, "IOS18_COMPAT"):
            check_native_settings(self.path)
        self.write(target="MixtapeWidgets", conditions="DEBUG MIXTAPE_HOST_APP")
        with self.assertRaisesRegex(ValueError, "host routing"):
            check_native_settings(self.path, target_name="MixtapeWidgets")

    def test_wrong_sdk_or_effective_minimum_is_rejected(self):
        for sdk in ("iphonesimulator26.2", "macosx26.2", "iphoneos26.0"):
            with self.subTest(sdk=sdk):
                self.write(sdk=sdk)
                with self.assertRaisesRegex(ValueError, "SDK_NAME"):
                    check_native_settings(self.path)
        self.write(minimum="18.0")
        with self.assertRaisesRegex(ValueError, "DEPLOYMENT_TARGET"):
            check_native_settings(self.path)

    def test_xcode_patch_release_is_pinned(self):
        self.path.write_text("Xcode 26.2\nBuild version 17C52\n", encoding="utf-8")
        self.assertEqual(check_xcode_version(self.path)["version"], "26.2")
        self.path.write_text("Xcode 26.1\nBuild version 17B55\n", encoding="utf-8")
        with self.assertRaises(ValueError):
            check_xcode_version(self.path)

    def test_default_effective_settings_remain_ios18(self):
        self.write(minimum="18.0", conditions="DEBUG IOS18_COMPAT MIXTAPE_HOST_APP", sdk="iphoneos26.2")
        self.assertEqual(check_build_settings(self.path)["minimumIOS"], "18.0")


class SigningMetadataTests(unittest.TestCase):
    def test_ios26_metadata_requires_explicit_profile_and_matching_widget(self):
        host = {"CFBundleIdentifier": HOST_BUNDLE_ID, "CFBundleVersion": "49",
                "CFBundleShortVersionString": "1.0.41", "MinimumOSVersion": "26.0"}
        widget = dict(host, CFBundleIdentifier=WIDGET_BUNDLE_ID,
                      NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})
        self.assertEqual(metadata_problems(host, widget, "49", minimum_ios="26.0"), [])
        self.assertTrue(metadata_problems(host, widget, "49"))
        widget["MinimumOSVersion"] = "18.0"
        self.assertIn("Host/widget mismatch for MinimumOSVersion", metadata_problems(host, widget, "49", "26.0"))


class BinaryMinimumTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="mixtape-ios26-binary-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.app = Path(self.temporary.name) / "Mixtape.app"
        self.app.mkdir()
        (self.app / "Info.plist").write_bytes(plistlib.dumps({"MinimumOSVersion": "26.0", "CFBundleExecutable": "Mixtape"}))
        (self.app / "Mixtape").write_bytes(b"fixture")
        framework = self.app / "Frameworks/Legacy.framework"
        framework.mkdir(parents=True)
        (framework / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Legacy"}))
        (framework / "Legacy").write_bytes(b"fixture")

    @staticmethod
    def tool(command, *, minimum="26.0", architecture="arm64", platform="IOS", **kwargs):
        if command[1] == "lipo":
            return subprocess.CompletedProcess(command, 0, stdout=architecture + "\n", stderr="")
        if command[1] == "vtool":
            value = "12.0" if Path(command[-1]).name == "Legacy" else minimum
            return subprocess.CompletedProcess(command, 0, stdout=f"platform {platform}\nminos {value}\nsdk 26.2\n", stderr="")
        return subprocess.CompletedProcess(command, 1, stdout="", stderr="unsupported fixture command")

    def test_ios26_accepts_older_arm64_embedded_frameworks(self):
        with patch("validate_ios18_binary.subprocess.run", side_effect=self.tool):
            report = validate_app(self.app, minimum_ios="26.0")
        self.assertEqual(report["problems"], [])
        self.assertEqual(len(report["binaries"]), 2)

    def test_code_requiring_future_ios_or_non_generic_arm64_is_rejected(self):
        with patch("validate_ios18_binary.subprocess.run", side_effect=lambda command, **kwargs: self.tool(command, minimum="27.0", **kwargs)):
            self.assertTrue(validate_app(self.app, minimum_ios="26.0")["problems"])
        with patch("validate_ios18_binary.subprocess.run", side_effect=lambda command, **kwargs: self.tool(command, architecture="arm64e", **kwargs)):
            self.assertTrue(validate_app(self.app, minimum_ios="26.0")["problems"])

    def test_simulator_arm64_is_not_a_device_binary(self):
        with patch("validate_ios18_binary.subprocess.run", side_effect=lambda command, **kwargs: self.tool(command, platform="IOSSIMULATOR", **kwargs)):
            with self.assertRaisesRegex(ValueError, "Unexpected platform"):
                minimum_versions(self.app / "Mixtape")

    def test_default_binary_profile_still_requires_ios18_app_metadata(self):
        with patch("validate_ios18_binary.subprocess.run", side_effect=self.tool):
            self.assertTrue(validate_app(self.app)["problems"])

    def test_malformed_version_is_reportable_not_an_attribute_error(self):
        for value in (None, "", "twenty-six", "26.-1", "26.0.0.1"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                version_tuple(value)


if __name__ == "__main__":
    unittest.main()
