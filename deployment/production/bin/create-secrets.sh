#!/bin/bash
# New disposable stage only; never overwrite existing credentials.
set -euo pipefail
umask 077
[[ $# == 1 && $1 == /* && ! -e $1 && ! -L $1 && $(id -u) == 0 ]] || exit 1
mkdir -m 700 -- "$1"
for name in prod_stage_admin.password prod_app.password prod_bearer.password prod_entry.password prod_search.password prod_archive.key prod_entry.key prod_cursor.key prod_rate.key; do
    od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n' > "$1/$name"
    printf '\n' >> "$1/$name"
    chmod 400 "$1/$name"
done
chown 10001:10001 "$1"/prod_{app,bearer,entry,search}.password "$1"/prod_{archive,entry,cursor,rate}.key
printf 'Stage-only secret files created; no values displayed.\n'
