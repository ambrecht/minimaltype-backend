#!/bin/bash
# Key stays in curl's stdin configuration, never argv or output.
set -euo pipefail
key=$(cat "${MT_PROD_STAGE_SECRET_DIR:?}/prod_archive.key")
[[ $key =~ ^[0-9a-f]{64}$ && ${MT_PROD_STAGE_ARCHIVE_KEY_ID:?} =~ ^[a-z0-9-]{1,32}$ && ${MT_PROD_STAGE_ARCHIVE_PORT:?} =~ ^[0-9]{4,5}$ ]] || exit 1
{
  printf 'header = "Host: minimaltype-prod-archive.invalid"\n'
  printf 'header = "X-MinimalType-Production-Archive-Key-Id: %s"\n' "$MT_PROD_STAGE_ARCHIVE_KEY_ID"
  printf 'header = "X-MinimalType-Production-Archive-Key: %s"\n' "$key"
} | curl --config - --noproxy '*' --silent --fail --max-time 5 --output /dev/null "http://127.0.0.1:$MT_PROD_STAGE_ARCHIVE_PORT/internal/v1/prod-archive/ready"
