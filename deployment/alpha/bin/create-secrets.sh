#!/bin/bash
# Explicit, one-time operator command. Does not read or alter an existing key.
set -euo pipefail
umask 077
[[ $# == 1 && $1 == /* && ! -e $1 && ! -L $1 ]] || {
    echo 'Choose an absent absolute secret directory.' >&2; exit 1;
}
[[ $(id -u) == 0 ]] || { echo 'Run as root to set numeric runtime ownership.' >&2; exit 1; }
mkdir -m 700 -- "$1"
for secret in alpha_admin.password alpha_app.password alpha_auth.password alpha_service.key alpha_cursor.key; do
    od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' > "$1/$secret"
    printf '\n' >> "$1/$secret"
    chmod 400 "$1/$secret"
done
# Compose file secrets are bind mounts; uid/gid properties are not enforced.
# Give the nonprivileged API only the four files it actually receives.
chown 10001:10001 "$1"/alpha_{app.password,auth.password,service.key,cursor.key}
printf 'Private Alpha secret directory created. Values not displayed.\n'
