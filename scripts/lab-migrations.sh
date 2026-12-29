# Sourced only by the disposable native/target PostgreSQL laboratory.
# Never accepts an externally supplied host, port, user, or database name.

verify_migration_bundle() {
  local directory=$1
  local listed actual
  listed=$(awk '{print $2}' "$directory/manifest.sha256") || return 1
  actual=$(find "$directory" -maxdepth 1 -type f -name '*.sql' -printf '%f\n' | sort) || return 1
  [[ "$listed" == "$actual" && -n "$actual" ]] || {
    echo 'Migration manifest does not describe the exact ordered SQL files.' >&2
    return 1
  }
  (cd "$directory" && sha256sum --strict -c manifest.sha256)
}

load_lab_migration_manifest() {
  verify_migration_bundle migrations || return 1
  cmp -s migrations/001_core.review.sql contracts/schema-review/001_core_schema.review.sql || {
    echo 'Historical review schema differs from canonical migration 001.' >&2
    return 1
  }
  migration_names=()
  migration_hashes=()
  local digest filename expected_position=1
  while read -r digest filename; do
    [[ "$digest" =~ ^[0-9a-f]{64}$ && "$filename" =~ ^[0-9]{3}_[a-z0-9_.]+[.]sql$ ]] || return 1
    [[ "${filename:0:3}" == "$(printf '%03d' "$expected_position")" ]] || return 1
    migration_names+=("$filename")
    migration_hashes+=("$digest")
    expected_position=$((expected_position + 1))
  done < migrations/manifest.sha256
  printf 'PASS canonical migration manifest and historical review copy (%s migrations)\n' "${#migration_names[@]}"
}

lab_migration_psql() {
  local database=$1
  shift
  case "$database" in
    mt_genesis_lab|mt_genesis_migration_failure) ;;
    *) echo 'Refusing to access a non-lab migration database.' >&2; return 1 ;;
  esac
  "$P/psql" -X -h 127.0.0.1 -p 58717 -U "$(id -un)" -d "$database" -v ON_ERROR_STOP=1 "$@"
}

initialize_lab_migration_ledger() {
  local database=$1
  lab_migration_psql "$database" <<'SQL'
CREATE TABLE public.genesis_migration_lab_marker (
    marker text PRIMARY KEY CHECK (marker = 'GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY')
);
INSERT INTO public.genesis_migration_lab_marker VALUES ('GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY');
CREATE TABLE public.genesis_lab_migrations (
    position integer PRIMARY KEY CHECK (position > 0),
    filename text UNIQUE NOT NULL,
    sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
    status text NOT NULL CHECK (status IN ('pending', 'applied')),
    started_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    applied_at timestamptz,
    CHECK ((status = 'applied') = (applied_at IS NOT NULL))
);
REVOKE ALL ON public.genesis_migration_lab_marker, public.genesis_lab_migrations FROM PUBLIC;
SQL
}

verify_lab_migration_history() {
  local database=$1 marker observed row index=0
  marker=$(lab_migration_psql "$database" -At -c 'SELECT marker FROM public.genesis_migration_lab_marker') || return 1
  [[ "$marker" == GENESIS_SYNTHETIC_MIGRATION_LAB_ONLY ]] || return 1
  verify_migration_bundle migrations >/dev/null || return 1
  observed=$(lab_migration_psql "$database" -AtF '|' -c "SELECT position, filename, sha256, status FROM public.genesis_lab_migrations ORDER BY position") || return 1
  if [[ -n "$observed" ]]; then
    while IFS= read -r row; do
      if ((index >= ${#migration_names[@]})); then
        echo 'Unknown migration history entry.' >&2
        return 1
      fi
      local expected="$((index + 1))|${migration_names[index]}|${migration_hashes[index]}|applied"
      [[ "$row" == "$expected" ]] || {
        echo 'Migration history differs, is interrupted, or is out of order; manual review required.' >&2
        return 1
      }
      index=$((index + 1))
    done <<< "$observed"
  fi
  verified_migration_count=$index
}

apply_lab_migration() {
  local database=$1 filename=$2 index=-1 i
  verify_lab_migration_history "$database" || return 1
  for i in "${!migration_names[@]}"; do
    if [[ "${migration_names[i]}" == "$filename" ]]; then index=$i; break; fi
  done
  ((index >= 0)) || { echo 'Migration absent from canonical manifest.' >&2; return 1; }
  if ((index < verified_migration_count)); then
    echo "Already applied: $filename"
    return 0
  fi
  ((index == verified_migration_count)) || {
    echo 'Refusing to skip a migration.' >&2
    return 1
  }
  local position=$((index + 1)) digest=${migration_hashes[index]}
  # Historical migration files control their own SQL transactions.
  # A separately committed pending record prevents unsafe automatic replay
  # after interruption between DDL commit and ledger confirmation.
  lab_migration_psql "$database" -v position="$position" -v filename="$filename" -v digest="$digest" <<'SQL' || return 1
INSERT INTO public.genesis_lab_migrations (position, filename, sha256, status)
VALUES (:'position'::integer, :'filename', :'digest', 'pending');
SQL
  lab_migration_psql "$database" -f "migrations/$filename" || return 1
  lab_migration_psql "$database" -v position="$position" <<'SQL' || return 1
UPDATE public.genesis_lab_migrations
SET status = 'applied', applied_at = clock_timestamp()
WHERE position = :'position'::integer AND status = 'pending';
SQL
  verify_lab_migration_history "$database" || return 1
  ((verified_migration_count == position))
}

assert_lab_migrations_complete() {
  verify_lab_migration_history "$1" || return 1
  ((verified_migration_count == ${#migration_names[@]})) || return 1
  printf 'PASS complete migration ledger (%s verified applied entries)\n' "$verified_migration_count"
}

probe_migration_bundle_drift() (
  set -euo pipefail
  local copy
  copy=$(mktemp -d /tmp/mt-migration-drift.XXXXXX)
  trap 'rm -rf "$copy"' EXIT
  cp migrations/*.sql migrations/manifest.sha256 "$copy/"
  printf '\n-- synthetic drift\n' >> "$copy/${migration_names[0]}"
  if verify_migration_bundle "$copy" >/dev/null 2>&1; then
    echo 'Modified migration unexpectedly accepted.' >&2
    exit 1
  fi
  cp "migrations/${migration_names[0]}" "$copy/"
  touch "$copy/999_unlisted.sql"
  if verify_migration_bundle "$copy" >/dev/null 2>&1; then
    echo 'Unlisted migration unexpectedly accepted.' >&2
    exit 1
  fi
  echo 'PASS rejected altered and unlisted migration files'
)

probe_interrupted_migration() {
  local failure_db=mt_genesis_migration_failure
  "$P/createdb" -h 127.0.0.1 -p 58717 -U "$(id -un)" "$failure_db"
  initialize_lab_migration_ledger "$failure_db"
  apply_lab_migration "$failure_db" 001_core.review.sql
  apply_lab_migration "$failure_db" 002_async_search.sql
  apply_lab_migration "$failure_db" 003_identity_capability.sql
  # Exercise a tampered persisted checksum in this sacrificial database, then
  # restore the known manifest value before probing migration 004 rollback.
  lab_migration_psql "$failure_db" -c "UPDATE public.genesis_lab_migrations SET sha256 = repeat('0', 64) WHERE position = 1"
  if verify_lab_migration_history "$failure_db"; then
    echo 'Tampered applied checksum unexpectedly verified.' >&2
    return 1
  fi
  lab_migration_psql "$failure_db" -v original_digest="${migration_hashes[0]}" <<'SQL'
UPDATE public.genesis_lab_migrations SET sha256 = :'original_digest' WHERE position = 1;
SQL
  verify_lab_migration_history "$failure_db"
  echo 'PASS rejected tampered persisted migration checksum'
  # The legacy original deliberately has no matching archived change.
  # Migration 004 must fail rather than infer an identity.
  lab_migration_psql "$failure_db" <<'SQL'
INSERT INTO genesis.accounts (owner_id)
VALUES ('fba009a3-bdc3-4675-8217-61c259bca6ed');
INSERT INTO genesis.originals (
    owner_id, session_id, schema_version, completed_at, original_utf8, utf16_units
) VALUES (
    'fba009a3-bdc3-4675-8217-61c259bca6ed',
    '00000000-0000-4000-8000-000000005200',
    1, now(), convert_to('synthetic legacy gap', 'UTF8'), 20
);
SQL
  if apply_lab_migration "$failure_db" 004_archive_reference.sql; then
    echo 'Incomplete archive history unexpectedly migrated.' >&2
    return 1
  fi
  lab_migration_psql "$failure_db" <<'SQL'
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'genesis' AND table_name = 'originals'
          AND column_name = 'archive_seq'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.genesis_lab_migrations
        WHERE position = 4 AND status = 'pending' AND applied_at IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM genesis.originals
        WHERE original_utf8 = convert_to('synthetic legacy gap', 'UTF8')
    ) THEN
        RAISE EXCEPTION 'failed migration changed original, lost pending ledger or leaked DDL';
    END IF;
END;
$$;
SQL
  if apply_lab_migration "$failure_db" 004_archive_reference.sql; then
    echo 'Interrupted migration unexpectedly replayed.' >&2
    return 1
  fi
  if apply_lab_migration "$failure_db" 005_identity_definer_ownership.sql; then
    echo 'Interrupted migration unexpectedly skipped.' >&2
    return 1
  fi
  echo 'PASS failed migration rolled back DDL, retained original and blocked replay/skip'
}
