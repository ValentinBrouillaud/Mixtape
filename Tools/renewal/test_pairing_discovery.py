import contextlib
import io
import json
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest
from unittest.mock import patch

import export_pairing as exporter
from test_export_pairing import classic


class SocketFixture:
    def __init__(self, response):
        self.response = response
        self.sent = b''

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False

    def sendall(self, data):
        self.sent += data

    def recv(self, count):
        # Exercise fragmented TCP responses rather than assuming one recv.
        result, self.response = self.response[:min(count, 7)], self.response[min(count, 7):]
        return result


def packet(response, *, tag=1):
    data = plistlib.dumps(response)
    return struct.pack('<IIII', len(data) + 16, 1, 8, tag) + data


class DiscoveryTests(unittest.TestCase):
    def test_missing_system_buid_comes_from_service_without_changing_original(self):
        record = classic()
        del record['SystemBUID']
        original = plistlib.dumps(record)
        with patch.object(exporter, '_usbmux_request', return_value={'BUID': 'SYNTHETIC-SYSTEM'}) as request:
            completed = plistlib.loads(exporter.complete_system_buid(original))
        request.assert_called_once_with({'MessageType': 'ReadBUID'})
        self.assertNotIn('SystemBUID', plistlib.loads(original))
        self.assertEqual(completed, dict(record, SystemBUID='SYNTHETIC-SYSTEM'))

    def test_existing_buid_and_remote_records_do_not_request_system_identity(self):
        for record in [classic(), {'private_key': b'synthetic', 'public_key': b'synthetic', 'identifier': 'remote'}]:
            data = plistlib.dumps(record)
            with patch.object(exporter, '_usbmux_request', side_effect=AssertionError('Must not replace identity')):
                self.assertEqual(exporter.complete_system_buid(data), data)

    def test_device_list_uses_only_usb_and_deduplicates_serial_spellings(self):
        modern = '000000010000000000000002'
        devices = [{'Properties': {'ConnectionType': 'USB', 'SerialNumber': modern}},
                   {'Properties': {'ConnectionType': 'USB', 'SerialNumber': modern[:8] + '-' + modern[8:]}},
                   {'Properties': {'ConnectionType': 'Network', 'SerialNumber': 'B' * 40}},
                   {'Properties': {'ConnectionType': 'USB', 'SerialNumber': 'invalid'}}, None]
        with patch.object(exporter, '_usbmux_request', return_value={'DeviceList': devices}):
            self.assertEqual(exporter.connected_usb_devices(), [modern])

    def test_local_transport_handles_fragmented_response_and_encodes_request(self):
        fixture = SocketFixture(packet({'DeviceList': []}))
        with patch.object(exporter.socket, 'create_connection', return_value=fixture) as connect:
            self.assertEqual(exporter.connected_usb_devices(), [])
        connect.assert_called_once_with(('127.0.0.1', 27015), timeout=3)
        size, version, kind, tag = struct.unpack('<IIII', fixture.sent[:16])
        self.assertEqual((size, version, kind, tag), (len(fixture.sent), 1, 8, 1))
        self.assertEqual(plistlib.loads(fixture.sent[16:])['MessageType'], 'ListDevices')

    def test_invalid_or_oversized_packets_are_rejected_without_echoing_payload(self):
        marker = b'PRIVATE-SYNTHETIC-RECORD'
        for data in [struct.pack('<IIII', 16 + len(marker), 1, 8, 1) + marker,
                     packet({'private_key': marker}, tag=99),
                     struct.pack('<IIII', exporter.MAX_RECORD_BYTES + 17, 1, 8, 1), b'']:
            with self.subTest(data_length=len(data)):
                with patch.object(exporter.socket, 'create_connection', return_value=SocketFixture(data)):
                    with self.assertRaises(exporter.PairingExportError) as caught:
                        exporter.connected_usb_devices()
                self.assertNotIn(marker.decode(), str(caught.exception))

    def test_record_lookup_tries_exact_usb_serial_before_canonical_spelling(self):
        raw = '000000010000000000000002'
        canonical = '00000001-0000000000000002'
        data = plistlib.dumps({'synthetic': True})
        with patch.object(exporter, '_usbmux_request', side_effect=[{'Number': 2}, {'PairRecordData': data}]) as request:
            self.assertEqual(exporter.read_service_pairing(canonical, [raw]), data)
        self.assertEqual([call.args[0]['PairRecordID'] for call in request.call_args_list], [raw, canonical])

    def test_discovery_recognizes_raw_serial_and_ignores_system_configuration(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            record = folder / ('000000010000000000000002.PLIST')
            record.write_bytes(b'Not read during discovery')
            (folder / 'SystemConfiguration.plist').write_bytes(b'Not a device record')
            self.assertEqual(exporter.find_pairing_files([folder, folder / 'missing']), ([record], 0))

    def test_diagnostic_never_reads_or_exports_credentials_or_prints_identifiers(self):
        identifier = 'A' * 40
        stdout = io.StringIO()
        with patch('sys.argv', ['export_pairing.py', '--diagnose']), \
             patch.object(exporter, 'find_pairing_files', return_value=([Path(identifier + '.plist')], 0)), \
             patch.object(exporter, 'connected_usb_devices', return_value=[identifier]), \
             patch.object(exporter, 'export_pairing', side_effect=AssertionError('Must not export')), \
             patch.object(exporter, 'read_service_pairing', side_effect=AssertionError('Must not read')), \
             contextlib.redirect_stdout(stdout):
            exporter.main()
        self.assertNotIn(identifier.lower(), stdout.getvalue().lower())
        result = json.loads(stdout.getvalue())
        self.assertEqual(result['connectedUSBCount'], 1)
        self.assertIs(result['credentialsRead'], False)
        self.assertIs(result['exportPerformed'], False)


if __name__ == '__main__':
    unittest.main()
