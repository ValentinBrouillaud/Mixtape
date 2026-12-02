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


CLASSIC_KEYS = {'WiFiMACAddress', 'SystemBUID', 'RootPrivateKey', 'HostPrivateKey',
                'HostID', 'RootCertificate', 'UDID', 'EscrowBag', 'HostCertificate', 'DeviceCertificate'}
REMOTE_KEYS = {'private_key', 'public_key', 'identifier'}
DEVICE_ID = re.compile(r'(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\Z')


class PairingExportError(Exception):
    pass


def export_pairing(source: Path, destination: Path, device_id: str | None = None) -> str:
    """Read one explicitly selected record; preserve source and refuse overwrite."""
    if source.stat().st_size > 1024 * 1024:
        raise PairingExportError('Le fichier de jumelage dépasse la taille acceptée.')
    try:
        record = plistlib.loads(source.read_bytes())
    except Exception:
        raise PairingExportError('Le fichier choisi n’est pas un jumelage plist valide.') from None
    if not isinstance(record, dict):
        raise PairingExportError('Le jumelage doit être un dictionnaire plist.')
    if device_id is not None and not DEVICE_ID.fullmatch(device_id):
        raise PairingExportError('L’identifiant de l’iPhone n’a pas un format reconnu.')
    # Windows pairing stores often use the UDID as the filename, while the
    # on-device parser also requires it inside the exported record.
    derived = device_id or (source.stem if DEVICE_ID.fullmatch(source.stem) else None)
    if 'UDID' not in record and derived is not None and not REMOTE_KEYS.issubset(record):
        record['UDID'] = derived
    if 'UDID' in record and not isinstance(record['UDID'], str):
        raise PairingExportError('Le jumelage contient un identifiant d’appareil non valide.')
    if device_id and 'UDID' in record and record['UDID'].lower() != device_id.lower():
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
    args = parser.parse_args()
    try:
        source = args.source_file
        if source is None:
            directory = Path(os.environ.get('PROGRAMDATA', r'C:\ProgramData')) / 'Apple' / 'Lockdown'
            choices = sorted(path for path in directory.glob('*.plist') if DEVICE_ID.fullmatch(path.stem))
            if args.device_id:
                choices = [path for path in choices if path.stem.lower() == args.device_id.lower()]
            if len(choices) != 1:
                raise PairingExportError('Aucun jumelage unique trouvé. Branche l’iPhone, valide « Faire confiance », puis précise --source-file ou --device-id si nécessaire.')
            source = choices[0]
        output = args.output
        if output is None:
            local = os.environ.get('LOCALAPPDATA')
            if not local:
                raise PairingExportError('Indique un nouveau fichier avec --output sur ce système.')
            suffix = datetime.now(timezone.utc).strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(3)
            output = Path(local) / 'MixtapeRenewal' / ('Mixtape-' + suffix + '.mobiledevicepairing')
        mode = export_pairing(source, output, args.device_id)
        print(json.dumps({'exported': str(output), 'protocol': mode, 'sourceUnchanged': True}, ensure_ascii=True))
    except PairingExportError as error:
        parser.exit(1, str(error) + '\n')
    except OSError:
        # Do not let an exception include a pairing payload, source UDID or key.
        parser.exit(1, 'Export non effectué. Vérifie le jumelage sélectionné, les droits de lecture et que le fichier de destination n’existe pas.\n')


if __name__ == '__main__':
    main()
