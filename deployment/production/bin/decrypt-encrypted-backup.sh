#!/bin/bash
# Offline recovery host only: trusted ciphertext digest and recipient fingerprint.
# Publish no plaintext until authenticated decryption and the exact manifest pass.
set -euo pipefail
umask 077
[[ $# == 4 && -f $1 && ! -L $1 && $2 =~ ^[A-Fa-f0-9]{64}$ && $3 =~ ^([A-Fa-f0-9]{40}|[A-Fa-f0-9]{64})$ && ! -e $4 && ! -L $4 ]] || {
    echo 'Usage: decrypt-encrypted-backup.sh CIPHERTEXT TRUSTED_SHA256 VERIFIED_RECOVERY_FINGERPRINT NEW_PRIVATE_DIRECTORY' >&2; exit 1;
}
source_file=$(realpath "$1")
expected_hash=${2,,}
fingerprint=${3^^}
parent=$(realpath "$(dirname "$4")")
[[ -d $parent && -O $parent && $(stat -c %a "$parent") == 700 ]] || { echo 'Recovery parent must be an owned mode-0700 directory.' >&2; exit 1; }
destination="$parent/$(basename "$4")"
[[ ! -e $destination && ! -L $destination ]] || exit 1
work=$(mktemp -d "$parent/.recovery-pending.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
# Copy first: verify and decrypt the very same private bytes, not a mutable source.
cp -- "$source_file" "$work/ciphertext.gpg"
[[ $(sha256sum "$work/ciphertext.gpg" | cut -d' ' -f1) == "$expected_hash" ]] || { echo 'Ciphertext digest differs.' >&2; exit 1; }
# Use recovery keyring only; no external retrieval and no private identities in logs.
gpg --no-options --batch --no-tty --no-auto-key-retrieve --status-file "$work/gpg.status" \
    --output "$work/clear.tar" --decrypt "$work/ciphertext.gpg" >/dev/null 2>&1 || { echo 'Authenticated decryption failed.' >&2; exit 1; }
[[ $(awk '$1=="[GNUPG:]" && $2=="DECRYPTION_KEY" {print $4}' "$work/gpg.status") == "$fingerprint" ]] || { echo 'Unexpected recovery key.' >&2; exit 1; }
grep -qx '\[GNUPG:\] DECRYPTION_OKAY' "$work/gpg.status" || exit 1
mkdir -m 700 "$work/verified"
# Do not extract arbitrary tar paths, symlinks, device files or duplicate names.
# Only the four exact regular files are copied; their checksum list is itself
# authenticated by GPG. Verify each member independently before publication.
python3 "$(dirname "$0")/extract-verified-backup.py" "$work/clear.tar" "$work/verified"
# Same filesystem atomic rename; refuse an existing destination, including races.
mv -T --no-clobber -- "$work/verified" "$destination"
[[ ! -e $work/verified && -d $destination && ! -L $destination ]] || { echo 'Recovery destination already exists.' >&2; exit 1; }
printf 'Verified encrypted backup decrypted into a private restore directory.\n'
