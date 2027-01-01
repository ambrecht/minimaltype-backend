#!/bin/bash
# Synthetic CI only. No offsite data transfer, no real keyring or owner data.
set -euo pipefail
umask 077
[[ ${MT_STAGE_SYNTHETIC_RESTORE:-} == 1 && $# == 3 && -d $1 && -d $2 && ! -e $3 && ! -L $3 ]] || exit 1
backup=$(realpath "$1")
bin=$(realpath "$2")
destination=$3
# Refuse any other input than the fixture from the existing stage smoke test.
[[ $(wc -l < "$backup/originals.csv") == 1 && $(cut -d, -f3 "$backup/originals.csv") == "$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)" ]] || exit 1
work=$(mktemp -d /tmp/mt-encrypted-copy.XXXXXX)
trap 'for home in "$work"/{recipient,exporter,wrong}; do gpgconf --homedir "$home" --kill gpg-agent >/dev/null 2>&1 || true; done; rm -rf -- "$work"' EXIT
mkdir -m 700 "$work"/{recipient,exporter,wrong,copy}
# Recovery key generated independently, only its public key enters exporter.
GNUPGHOME="$work/recipient" gpg --no-options --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key 'Synthetic Stage Recovery <fixture@invalid.example>' ed25519 cert 1d >/dev/null 2>&1
fingerprint=$(GNUPGHOME="$work/recipient" gpg --no-options --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1=="fpr" {print $10; exit}')
[[ $fingerprint =~ ^([A-F0-9]{40}|[A-F0-9]{64})$ ]]
GNUPGHOME="$work/recipient" gpg --no-options --batch --quiet --pinentry-mode loopback --passphrase '' --quick-add-key "$fingerprint" cv25519 encr 1d >/dev/null 2>&1
GNUPGHOME="$work/recipient" gpg --no-options --batch --export "$fingerprint" | GNUPGHOME="$work/exporter" gpg --no-options --batch --quiet --import >/dev/null 2>&1
# No secret key copied into the exporter. Real recovery custody remains external.
[[ -z $(GNUPGHOME="$work/exporter" gpg --no-options --batch --with-colons --list-secret-keys 2>/dev/null | awk -F: '$1=="sec" || $1=="ssb"') ]]
GNUPGHOME="$work/exporter" bash "$bin/export-encrypted-backup.sh" "$backup" "$fingerprint" "$work/export.gpg" >/dev/null 2>&1
sha=$(sha256sum "$work/export.gpg" | cut -d' ' -f1)
cp "$work/export.gpg" "$work/copy/transferred.gpg"
[[ $(sha256sum "$work/copy/transferred.gpg" | cut -d' ' -f1) == "$sha" ]]
rm -- "$work/export.gpg"  # only this disposable encrypted fixture
# Fail closed on wrong digest and unavailable key, no plaintext published.
if GNUPGHOME="$work/recipient" bash "$bin/decrypt-encrypted-backup.sh" "$work/copy/transferred.gpg" "$(printf '%064d' 0)" "$fingerprint" "$work/copy/reject-digest"; then exit 1; fi
[[ ! -e $work/copy/reject-digest ]]
if GNUPGHOME="$work/wrong" bash "$bin/decrypt-encrypted-backup.sh" "$work/copy/transferred.gpg" "$sha" "$fingerprint" "$work/copy/reject-key"; then exit 1; fi
[[ ! -e $work/copy/reject-key ]]
# Even when an altered ciphertext's own hash is supplied, authenticated
# decryption must fail; no output directory may become visible.
python3 - "$work/copy/transferred.gpg" "$work/copy/corrupt.gpg" <<'PY_CORRUPT'
from pathlib import Path
import sys
raw = bytearray(Path(sys.argv[1]).read_bytes())
raw[-1] ^= 1
Path(sys.argv[2]).write_bytes(raw)
PY_CORRUPT
corrupt_sha=$(sha256sum "$work/copy/corrupt.gpg" | cut -d' ' -f1)
if GNUPGHOME="$work/recipient" bash "$bin/decrypt-encrypted-backup.sh" "$work/copy/corrupt.gpg" "$corrupt_sha" "$fingerprint" "$work/copy/reject-corrupt"; then exit 1; fi
[[ ! -e $work/copy/reject-corrupt ]]
GNUPGHOME="$work/recipient" bash "$bin/decrypt-encrypted-backup.sh" "$work/copy/transferred.gpg" "$sha" "$fingerprint" "$destination"
for name in database.dump roles.sql originals.csv SHA256SUMS; do cmp -s "$backup/$name" "$destination/$name"; done
printf 'PASS independent synthetic encrypted copy and verified decryption; wrong digest/key and tampering denied, four files byte-exact.\n'
