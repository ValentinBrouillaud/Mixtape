import plistlib
from pathlib import Path
import tempfile
import unittest

from export_pairing import (
    PairingExportError, export_pairing, normalize_device_id, select_pairing_source,
)


def classic():
    return {'WiFiMACAddress': '00:00:00:00:00:00', 'SystemBUID': 'SYNTHETIC', 'HostID': 'SYNTHETIC',
            'RootPrivateKey': b'synthetic-root-key', 'HostPrivateKey': b'synthetic-host-key',
            'RootCertificate': b'synthetic-root-cert', 'HostCertificate': b'synthetic-host-cert',
            'DeviceCertificate': b'synthetic-device-cert', 'EscrowBag': b'synthetic-escrow'}


class ExportTests(unittest.TestCase):
    def test_binary_windows_record_is_exported_without_modifying_source(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / ('A' * 40 + '.plist')
            original = plistlib.dumps(classic(), fmt=plistlib.FMT_BINARY)
            source.write_bytes(original)
            output = Path(temp) / 'Mixtape.mobiledevicepairing'
            self.assertEqual(export_pairing(source, output), 'lockdown')
            self.assertEqual(source.read_bytes(), original)
            result = plistlib.loads(output.read_bytes())
            self.assertEqual(result['UDID'], 'A' * 40)
            self.assertEqual(result['HostPrivateKey'], classic()['HostPrivateKey'])

    def test_remote_pairing_is_preserved_and_not_forced_to_lockdown(self):
        with tempfile.TemporaryDirectory() as temp:
            source, output = Path(temp) / 'remote.plist', Path(temp) / 'export.mobiledevicepairing'
            record = {'private_key': b'synthetic-private', 'public_key': b'synthetic-public', 'identifier': 'SYNTHETIC'}
            source.write_bytes(plistlib.dumps(record))
            self.assertEqual(export_pairing(source, output), 'remote-pairing')
            self.assertEqual(plistlib.loads(output.read_bytes()), record)

    def test_existing_destination_is_never_overwritten(self):
        with tempfile.TemporaryDirectory() as temp:
            source, output = Path(temp) / ('A' * 40 + '.plist'), Path(temp) / 'existing'
            source.write_bytes(plistlib.dumps(classic()))
            output.write_bytes(b'preserve-me')
            with self.assertRaises(FileExistsError): export_pairing(source, output)
            self.assertEqual(output.read_bytes(), b'preserve-me')

    def test_incomplete_or_ambiguous_credentials_are_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            source, output = Path(temp) / ('A' * 40 + '.plist'), Path(temp) / 'output'
            for record in [{}, dict(classic(), UDID='A' * 40, private_key=b'x', public_key=b'y', identifier='ambiguous')]:
                source.write_bytes(plistlib.dumps(record))
                with self.assertRaises(PairingExportError): export_pairing(source, output)
                self.assertFalse(output.exists())

    def test_selected_device_must_match_existing_record(self):
        with tempfile.TemporaryDirectory() as temp:
            source, output = Path(temp) / 'input.plist', Path(temp) / 'output'
            source.write_bytes(plistlib.dumps(dict(classic(), UDID='A' * 40)))
            with self.assertRaises(PairingExportError): export_pairing(source, output, 'B' * 40)
            self.assertFalse(output.exists())


class DeviceSelectionTests(unittest.TestCase):
    first = '00008110-001122334455aabb'
    second = '00008120-08090a0b0c0d0e0f'

    def test_normalizes_modern_ids_with_or_without_separator(self):
        for value in (self.first.upper(), self.first.replace('-', '').upper()):
            with self.subTest(value=value):
                self.assertEqual(normalize_device_id(value), self.first)

    def test_normalizes_legacy_device_id_without_changing_its_shape(self):
        self.assertEqual(normalize_device_id('A' * 40), 'a' * 40)

    def test_rejects_malformed_or_path_like_device_ids(self):
        for value in ('', 'A' * 39, 'A' * 41, 'G' * 24,
                      '00008110--001122334455aabb', '../' + self.first,
                      self.first + '.plist', '\uff10' * 24):
            with self.subTest(value=value), self.assertRaises(PairingExportError):
                normalize_device_id(value)

    def test_unique_usb_selects_its_record_among_historical_records(self):
        unrelated = Path('synthetic') / ('A' * 40 + '.plist')
        selected = Path('synthetic') / (self.first.upper() + '.plist')
        # Selection uses filenames only: neither path exists or contains secrets.
        result = select_pairing_source(
            [unrelated, selected], [self.first.replace('-', '').upper()]
        )
        self.assertEqual(result, (selected, self.first))

    def test_several_usb_devices_require_an_explicit_selection(self):
        files = [Path('synthetic') / (self.first + '.plist')]
        with self.assertRaises(PairingExportError) as caught:
            select_pairing_source(files, [self.first, self.second])
        self.assertIn('plusieurs', str(caught.exception).lower())

    def test_explicit_id_selects_correct_record_with_several_usb_devices(self):
        first_file = Path('synthetic') / (self.first + '.plist')
        second_file = Path('synthetic') / (self.second.upper() + '.plist')
        result = select_pairing_source(
            [first_file, second_file], [self.first, self.second],
            device_id=self.second.replace('-', '').upper(),
        )
        self.assertEqual(result, (second_file, self.second))

    def test_no_usb_and_several_records_reports_ambiguity_not_absence(self):
        files = [Path('synthetic') / (value + '.plist')
                 for value in (self.first, self.second)]
        with self.assertRaises(PairingExportError) as caught:
            select_pairing_source(files, [])
        self.assertIn('plusieurs', str(caught.exception).lower())

    def test_only_record_can_be_selected_without_a_connected_device(self):
        source = Path('synthetic') / ('A' * 40 + '.plist')
        self.assertEqual(select_pairing_source([source], []), (source, 'a' * 40))

    def test_usb_without_matching_record_never_exports_another_devices_record(self):
        historical = Path('synthetic') / ('A' * 40 + '.plist')
        result = select_pairing_source([historical], [self.first.replace('-', '')])
        self.assertEqual(result, (None, self.first))

    def test_explicit_id_can_select_among_offline_historical_records(self):
        first_file = Path('synthetic') / (self.first + '.plist')
        selected = Path('synthetic') / (self.second.replace('-', '') + '.plist')
        result = select_pairing_source(
            [first_file, selected], [], device_id=self.second.upper()
        )
        self.assertEqual(result, (selected, self.second))


if __name__ == '__main__':
    unittest.main()
