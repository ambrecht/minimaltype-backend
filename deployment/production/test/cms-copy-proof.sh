#!/bin/bash
# Local test-only proof using standard OpenSSL CMS authenticated encryption.
# Not an alternative production key-custody scheme or a change to GPG export.
set -euo pipefail
umask 077
[[ ${MT_STAGE_SYNTHETIC_RESTORE:-} == 1 && $# == 3 && -d $1 && -d $2 && ! -e $3 && ! -L $3 ]] || exit 1
backup=$(realpath "$1")
bin=$(realpath "$2")
destination=$3
[[ $(wc -l < "$backup/originals.csv") == 1 && $(cut -d, -f3 "$backup/originals.csv") == "$(printf 'CI only\nGrüße' | sha256sum | cut -d' ' -f1)" ]] || exit 1
work=$(mktemp -d /tmp/mt-cms-copy.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
mkdir -m 700 "$work"/{recipient,exporter,wrong,copy}
for role in recipient wrong; do
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=SyntheticStageRecovery' \
    -keyout "$work/$role/private.pem" -out "$work/$role/public.pem" >/dev/null 2>&1
done
# Only public certificate enters sender workspace; private key stays separate.
cp "$work/recipient/public.pem" "$work/exporter/public.pem"
(cd "$backup" && sha256sum --strict -c SHA256SUMS >/dev/null)
tar -C "$backup" -cf "$work/exporter/clear.tar" database.dump roles.sql originals.csv SHA256SUMS
openssl cms -encrypt -aes-256-gcm -binary -outform DER -in "$work/exporter/clear.tar" \
  -out "$work/exporter/export.cms" "$work/exporter/public.pem" >/dev/null 2>&1
# Verify actual envelope type AND content cipher, not just tool CLI labels.
openssl cms -cmsout -inform DER -in "$work/exporter/export.cms" -print > "$work/cms-structure"
grep -q 'id-smime-ct-authEnvelopedData' "$work/cms-structure"
grep -q 'aes-256-gcm' "$work/cms-structure"
sha=$(sha256sum "$work/exporter/export.cms" | cut -d' ' -f1)
cp "$work/exporter/export.cms" "$work/copy/transferred.cms"
[[ $(sha256sum "$work/copy/transferred.cms" | cut -d' ' -f1) == "$sha" ]]
rm -- "$work/exporter/clear.tar" "$work/exporter/export.cms"
# Actual independent negative recipient and altered-tag/ciphertext test. All
# decryption output, including possible partial plaintext, remains private.
if openssl cms -decrypt -binary -inform DER -in "$work/copy/transferred.cms" \
  -recip "$work/wrong/public.pem" -inkey "$work/wrong/private.pem" -out "$work/copy/wrong.tar" >/dev/null 2>&1; then
  echo 'Wrong recovery key unexpectedly accepted.' >&2; exit 1
fi
python3 - "$work/copy/transferred.cms" "$work/copy/corrupt.cms" <<'PY'
from pathlib import Path
import sys
raw = bytearray(Path(sys.argv[1]).read_bytes())
raw[-1] ^= 1
Path(sys.argv[2]).write_bytes(raw)
PY
if openssl cms -decrypt -binary -inform DER -in "$work/copy/corrupt.cms" \
  -recip "$work/recipient/public.pem" -inkey "$work/recipient/private.pem" -out "$work/copy/corrupt.tar" >/dev/null 2>&1; then
  echo 'Tampered CMS envelope unexpectedly accepted.' >&2; exit 1
fi
openssl cms -decrypt -binary -inform DER -in "$work/copy/transferred.cms" \
  -recip "$work/recipient/public.pem" -inkey "$work/recipient/private.pem" -out "$work/copy/verified.tar" >/dev/null 2>&1
mkdir -m 700 "$work/verified"
python3 "$bin/extract-verified-backup.py" "$work/copy/verified.tar" "$work/verified"
for name in database.dump roles.sql originals.csv SHA256SUMS; do cmp -s "$backup/$name" "$work/verified/$name"; done
# Native test owns destination's private parent and the entire disposable workspace.
mv -T --no-clobber "$work/verified" "$destination"
[[ ! -e $work/verified && -d $destination && ! -L $destination ]]
printf 'PASS actual authenticated CMS AES-256-GCM encrypted synthetic copy; wrong recipient/tampering denied, all four decrypted files byte-exact.\n'
