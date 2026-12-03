"""Export an existing pairing record for Mixtape; never print its credentials."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import socket
import struct


CLASSIC_KEYS = {'WiFiMACAddress', 'SystemBUID', 'RootPrivateKey', 'HostPrivateKey',
                'HostID', 'RootCertificate', 'UDID', 'EscrowBag', 'HostCertificate', 'DeviceCertificate'}
REMOTE_KEYS = {'private_key', 'public_key', 'identifier'}
DEVICE_ID = re.compile(r'(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\Z')
RAW_DEVICE_ID = re.compile(r'[0-9A-Fa-f]{24}\Z')
MAX_RECORD_BYTES = 1024 * 1024


class PairingExportError(Exception):
    pass


def normalize_device_id(value: str) -> str:
    value = value.strip()
    if RAW_DEVICE_ID.fullmatch(value):
        value = value[:8] + '-' + value[8:]
    if not DEVICE_ID.fullmatch(value):
        raise PairingExportError('L’identifiant de l’iPhone n’a pas un format reconnu.')
    return value.lower()


def pairing_directories() -> list[Path]:
    roots = [os.environ.get('ALLUSERSPROFILE'), os.environ.get('PROGRAMDATA')]
    directories = []
    for root in roots + [r'C:\ProgramData']:
        if root:
            path = Path(root) / 'Apple' / 'Lockdown'
            if path not in directories:
                directories.append(path)
    return directories


def find_pairing_files(directories: list[Path]) -> tuple[list[Path], int]:
    files, inaccessible = [], 0
    for directory in directories:
        try:
            for path in directory.iterdir():
                if path.suffix.lower() == '.plist' and path.is_file():
                    try:
                        normalize_device_id(path.stem)
                    except PairingExportError:
                        continue
                    if path not in files:
                        files.append(path)
        except FileNotFoundError:
            continue
        except OSError:
            inaccessible += 1
    return sorted(files), inaccessible


def _usbmux_request(message: dict) -> dict:
    """Bounded local usbmux plist request; never print a device or credential."""
    request = {'ClientVersionString': 'MixtapePairing', 'ProgName': 'MixtapePairing',
               'kLibUSBMuxVersion': 3, **message}
    body = plistlib.dumps(request)

    def receive(connection, count):
        data = bytearray()
        while len(data) < count:
            part = connection.recv(count - len(data))
            if not part:
                raise PairingExportError('Le service Apple a interrompu la réponse.')
            data.extend(part)
        return data

    try:
        with socket.create_connection(('127.0.0.1', 27015), timeout=3) as connection:
            connection.sendall(struct.pack('<IIII', 16 + len(body), 1, 8, 1) + body)
            size, version, kind, tag = struct.unpack('<IIII', receive(connection, 16))
            if not 16 < size <= MAX_RECORD_BYTES + 16 or (version, kind, tag) != (1, 8, 1):
                raise PairingExportError('Le service Apple a renvoyé une trame non reconnue.')
            payload = receive(connection, size - 16)
            try:
                response = plistlib.loads(payload)
            except Exception:
                raise PairingExportError('Le service Apple a renvoyé un plist non reconnu.') from None
        if not isinstance(response, dict):
            raise PairingExportError('Le service Apple a renvoyé une réponse non reconnue.')
        return response
    except OSError:
        raise PairingExportError('Le service USB Apple est inaccessible sur ce PC.') from None
    except (ValueError, plistlib.InvalidFileException, struct.error):
        raise PairingExportError('Le service Apple a renvoyé une réponse non reconnue.') from None


def connected_usb_devices() -> list[str]:
    response = _usbmux_request({'MessageType': 'ListDevices'})
    devices = response.get('DeviceList')
    if not isinstance(devices, list):
        raise PairingExportError('La liste des appareils n’est pas disponible auprès du service Apple.')
    result = []
    for device in devices:
        properties = device.get('Properties', {}) if isinstance(device, dict) else {}
        if not isinstance(properties, dict) or properties.get('ConnectionType') != 'USB':
            continue
        serial = properties.get('SerialNumber')
        if isinstance(serial, str):
            try:
                normalized = normalize_device_id(serial)
            except PairingExportError:
                continue
            if not any(normalize_device_id(item) == normalized for item in result):
                result.append(serial)
    return result


def select_pairing_source(files: list[Path], usb_devices: list[str],
                          device_id: str | None = None) -> tuple[Path | None, str]:
    """Select an identity before reading any pairing credentials."""
    connected = {normalize_device_id(value) for value in usb_devices}
    if device_id is not None:
        selected = normalize_device_id(device_id)
    elif len(connected) == 1:
        selected = next(iter(connected))
    elif len(connected) > 1:
        raise PairingExportError('Plusieurs iPhone sont connectés en USB. Débranche les autres ou précise --device-id.')
    else:
        stored = {normalize_device_id(path.stem) for path in files}
        if len(stored) == 1:
            selected = next(iter(stored))
        elif len(stored) > 1:
            raise PairingExportError(
                f'Plusieurs jumelages enregistrés ({len(stored)}), mais aucun iPhone visible en USB. '
                'Ouvre Appareils Apple ou iTunes et vérifie que l’iPhone y apparaît. '
                'Tu peux aussi sélectionner ton iPhone avec --device-id (identifiant affiché dans Sideloadly).')
        else:
            raise PairingExportError(
                'Aucun fichier de jumelage trouvé et aucun iPhone visible en USB. '
                'Ouvre Appareils Apple ou iTunes, déverrouille l’iPhone et vérifie sa détection. '
                'Utilise --diagnose pour afficher les compteurs sans données privées.')
    matching = [path for path in files if normalize_device_id(path.stem) == selected]
    # Multiple spellings can coexist; ask usbmux for its authoritative record.
    return (matching[0] if len(matching) == 1 else None), selected


def read_service_pairing(device_id: str, usb_devices: list[str]) -> bytes:
    canonical = normalize_device_id(device_id)
    variants = [value for value in usb_devices if normalize_device_id(value) == canonical]
    variants += [canonical]
    if '-' in canonical:
        variants.append(canonical.replace('-', ''))
    for value in dict.fromkeys(variants):
        response = _usbmux_request({'MessageType': 'ReadPairRecord', 'PairRecordID': value})
        data = response.get('PairRecordData')
        if isinstance(data, bytes) and 0 < len(data) <= MAX_RECORD_BYTES:
            return data
    raise PairingExportError(
        'Le service Apple ne fournit pas le jumelage sélectionné : il est absent ou sa lecture est refusée. '
        'Vérifie l’iPhone dans Appareils Apple ou iTunes, puis relance ce script.')


def complete_system_buid(data: bytes) -> bytes:
    """Some Windows records keep this value in usbmux instead of the device file."""
    try:
        record = plistlib.loads(data)
    except Exception:
        raise PairingExportError('Le fichier choisi n’est pas un jumelage plist valide.') from None
    classic_fields = CLASSIC_KEYS - {'SystemBUID', 'UDID'}
    if not isinstance(record, dict) or 'SystemBUID' in record or not classic_fields.issubset(record):
        return data
    response = _usbmux_request({'MessageType': 'ReadBUID'})
    buid = response.get('BUID')
    if not isinstance(buid, str) or not buid.strip() or '\0' in buid:
        raise PairingExportError('Le jumelage est incomplet et le service Apple ne fournit pas son SystemBUID.')
    record['SystemBUID'] = buid
    return plistlib.dumps(record, fmt=plistlib.FMT_XML)


def export_pairing(source: Path, destination: Path, device_id: str | None = None,
                   *, complete_buid: bool = False) -> str:
    """Read one explicitly selected record; preserve source and refuse overwrite."""
    if source.stat().st_size > MAX_RECORD_BYTES:
        raise PairingExportError('Le fichier de jumelage dépasse la taille acceptée.')
    data = source.read_bytes()
    return export_pairing_data(complete_system_buid(data) if complete_buid else data,
                               destination, device_id, source.stem)


def export_pairing_data(data: bytes, destination: Path, device_id: str | None = None,
                        source_identifier: str | None = None) -> str:
    if len(data) > MAX_RECORD_BYTES:
        raise PairingExportError('Le fichier de jumelage dépasse la taille acceptée.')
    try:
        record = plistlib.loads(data)
    except Exception:
        raise PairingExportError('Le fichier choisi n’est pas un jumelage plist valide.') from None
    if not isinstance(record, dict):
        raise PairingExportError('Le jumelage doit être un dictionnaire plist.')
    selected = normalize_device_id(device_id) if device_id is not None else None
    # Windows pairing stores often use the UDID as the filename, while the
    # on-device parser also requires it inside the exported record.
    try:
        original_identifier = device_id or source_identifier
        derived = normalize_device_id(original_identifier) if original_identifier else None
        if derived and len(derived) == 40:
            # Preserve the spelling of legacy records while comparing canonically.
            derived = original_identifier.strip()
    except PairingExportError:
        derived = None
    if 'UDID' not in record and derived is not None and not REMOTE_KEYS.issubset(record):
        record['UDID'] = derived
    if 'UDID' in record and not isinstance(record['UDID'], str):
        raise PairingExportError('Le jumelage contient un identifiant d’appareil non valide.')
    if selected and 'UDID' in record and normalize_device_id(record['UDID']) != selected:
        raise PairingExportError('Le fichier ne correspond pas à l’iPhone sélectionné.')
    classic, remote = CLASSIC_KEYS.issubset(record), REMOTE_KEYS.issubset(record)
    if classic == remote:
        raise PairingExportError('Jumelage incomplet ou ambigu. Refais le jumelage USB ou choisis un fichier Remote Pairing complet.')
    if classic:
        for key in ('HostPrivateKey', 'RootPrivateKey', 'HostCertificate', 'RootCertificate', 'DeviceCertificate'):
            if not isinstance(record[key], bytes) or not record[key]:
                raise PairingExportError('Le jumelage contient un certificat ou une clé manquante.')
    else:
        for key in ('private_key', 'public_key'):
            if not isinstance(record[key], bytes) or not record[key]:
                raise PairingExportError('Le jumelage distant contient une clé manquante.')
    destination.parent.mkdir(parents=True, exist_ok=True)
    content = plistlib.dumps(record, fmt=plistlib.FMT_XML)
    # No overwrite, including when source and destination resolve identically.
    descriptor = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(content)
    except Exception:
        destination.unlink(missing_ok=True)
        raise
    return 'remote-pairing' if remote else 'lockdown'


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-file', type=Path, help='One existing pairing plist, selected explicitly.')
    parser.add_argument('--device-id', help='Optional iPhone UDID, as displayed by Sideloadly.')
    parser.add_argument('--output', type=Path, help='New output file. Existing files are never overwritten.')
    parser.add_argument('--diagnose', action='store_true', help='Show discovery counts only; never export or read pairing credentials.')
    args = parser.parse_args()
    try:
        selected = normalize_device_id(args.device_id) if args.device_id else None
        files, inaccessible = find_pairing_files(pairing_directories())
        usb_devices, discovery_error = [], None
        try:
            usb_devices = connected_usb_devices()
        except PairingExportError as error:
            discovery_error = str(error)
        if args.diagnose:
            print(json.dumps({'pairingFileCount': len(files),
                              'storedDeviceCount': len({normalize_device_id(p.stem) for p in files}),
                              'connectedUSBCount': len(usb_devices),
                              'inaccessibleStoreCount': inaccessible,
                              'appleServiceIssue': discovery_error,
                              'credentialsRead': False, 'exportPerformed': False}, ensure_ascii=True))
            return
        source = args.source_file
        if source is None:
            try:
                source, selected = select_pairing_source(files, usb_devices, selected)
            except PairingExportError as error:
                extra = (' ' + discovery_error) if discovery_error else ''
                if inaccessible:
                    extra += ' Le dossier de jumelage est inaccessible ; essaie un terminal administrateur.'
                raise PairingExportError(str(error) + extra) from None
        output = args.output
        if output is None:
            local = os.environ.get('LOCALAPPDATA')
            if not local:
                raise PairingExportError('Indique un nouveau fichier avec --output sur ce système.')
            suffix = datetime.now(timezone.utc).strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(3)
            output = Path(local) / 'MixtapeRenewal' / ('Mixtape-' + suffix + '.mobiledevicepairing')
        if source is not None:
            try:
                mode = export_pairing(source, output, selected, complete_buid=True)
            except PermissionError:
                if args.source_file is not None or selected is None:
                    raise
                data = complete_system_buid(read_service_pairing(selected, usb_devices))
                mode = export_pairing_data(data, output, selected)
        else:
            data = complete_system_buid(read_service_pairing(selected, usb_devices))
            mode = export_pairing_data(data, output, selected)
        print(json.dumps({'exported': str(output), 'protocol': mode, 'sourceUnchanged': True}, ensure_ascii=True))
    except PairingExportError as error:
        parser.exit(1, str(error) + '\n')
    except OSError:
        # Do not let an exception include a pairing payload, source UDID or key.
        parser.exit(1, 'Export non effectué. Vérifie le jumelage sélectionné, les droits de lecture et que le fichier de destination n’existe pas.\n')


if __name__ == '__main__':
    main()
