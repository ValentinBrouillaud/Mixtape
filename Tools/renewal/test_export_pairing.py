import plistlib
from pathlib import Path
import tempfile
import unittest

from export_pairing import PairingExportError, export_pairing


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


if __name__ == '__main__':
    unittest.main()
