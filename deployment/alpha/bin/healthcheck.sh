#!/bin/sh
# Curl reads the key from stdin, never process arguments or a verbose log.
set -eu
key=$(cat /run/secrets/alpha_service.key)
case "$key" in *[!0-9a-f]*|'') exit 1 ;; esac
[ "${#key}" -eq 64 ] || exit 1
printf 'header = "X-MinimalType-Alpha-Key: %s"\n' "$key" |
    curl --config - --silent --fail --max-time 4 --output /dev/null \
        --header 'Host: api-alpha.ambrecht.de' http://127.0.0.1:8789/api/ready
