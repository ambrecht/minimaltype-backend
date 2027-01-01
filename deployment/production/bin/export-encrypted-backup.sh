#!/bin/bash
# Encrypt an already verified backup for an independently confirmed GPG
# recipient. No upload, automatic purchases, network or deletion of originals.
set -euo pipefail
umask 077
[[ $# == 3 && -d $1 && $2 =~ ^[A-Fa-f0-9]{40,64}$ && ! -e $3 && ! -L $3 ]] || {
    echo 'Usage: export-encrypted-backup.sh BACKUP_DIRECTORY VERIFIED_FINGERPRINT NEW_OUTPUT_FILE' >&2; exit 1;
}
backup=$(realpath "$1")
(cd "$backup" && sha256sum -c SHA256SUMS >/dev/null)
# --trust-model always is intentional only for an externally verified full
# fingerprint, never a username/email or automatically downloaded public key.
[[ $(gpg --batch --with-colons --list-keys "$2" | awk -F: '$1=="fpr" {print $10; exit}') == "${2^^}" ]] || exit 1
temporary=$(mktemp "${3}.pending.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
tar -C "$backup" -cf - database.dump roles.sql originals.csv SHA256SUMS |
    gpg --batch --yes --trust-model always --recipient "$2" --encrypt --output "$temporary"
# Do not overwrite another export if the target appeared concurrently.
ln -- "$temporary" "$3"
printf 'Encrypted backup exported. Transfer separately to owner-controlled storage.\n'
