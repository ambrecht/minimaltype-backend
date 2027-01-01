#!/usr/bin/env bash
# Synthetic disaster-recovery drill. No production config, credentials or dumps.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
export PGOPTIONS='-c timezone=UTC'
source_admin=$(id -un)
source_endpoint=(-h 127.0.0.1 -p 58717 -U "$source_admin")
database=mt_genesis_lab

marker=$("$P/psql" -X "${source_endpoint[@]}" -d "$database" -At -v ON_ERROR_STOP=1 \
  -c 'SELECT marker FROM public.lab_marker')
[[ "$marker" == GENESIS_SYNTHETIC_LAB_ONLY ]] || { echo 'Refusing non-synthetic backup source.' >&2; exit 1; }
# Only the laboratory's ordinary lowercase bootstrap identifier is supported.
# Preserve that same bootstrap role/OID in the fresh cluster so GRANTED BY
# role membership statements retain their original authority.
[[ "$source_admin" =~ ^[a-z_][a-z0-9_]*$ ]] || {
  echo 'Unexpected synthetic source administrator identifier.' >&2
  exit 1
}

recovery_directory=$(mktemp -d /tmp/mt-genesis-recovery.XXXXXX)
chmod 700 "$recovery_directory"
restore_cluster="$recovery_directory/cluster"
cleanup() {
  if [[ -d "$restore_cluster" ]]; then
    "$P/pg_ctl" -D "$restore_cluster" -m immediate -w stop >/dev/null 2>&1 || true
  fi
  rm -rf "$recovery_directory"
}
trap cleanup EXIT

# Retain database ownership, privileges, policies, functions and every table.
# Roles are global, so they require a separate roles-only dump. No passwords.
"$P/pg_dump" "${source_endpoint[@]}" --format=custom --file="$recovery_directory/database.dump" "$database"
"$P/pg_dumpall" "${source_endpoint[@]}" --roles-only --no-role-passwords --file="$recovery_directory/roles.sql"
[[ -s "$recovery_directory/database.dump" && -s "$recovery_directory/roles.sql" ]]
printf 'Synthetic database backup bytes: %s\n' "$(wc -c < "$recovery_directory/database.dump")"

"$P/initdb" -D "$restore_cluster" -L "$T/usr/share/postgresql/17" \
  --username="$source_admin" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
printf '%s\n' '# synthetic restore laboratory only' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$restore_cluster/pg_hba.conf"
source scripts/restore-lab-listener.sh
restore_port=$(start_synthetic_restore_listener "$P" "$restore_cluster" "$recovery_directory" "$source_admin")
restore_endpoint=(-h 127.0.0.1 -p "$restore_port" -U "$source_admin")
# The fresh initdb already created precisely the source bootstrap role.
# Remove only that exact CREATE, require one match, and keep all ALTER/GRANT
# statements, including original grantor identities. Never ignore SQL errors.
awk -v expected="CREATE ROLE $source_admin;" '
  $0 == expected { removed++; next }
  { print }
  END { if (removed != 1) exit 1 }
' "$recovery_directory/roles.sql" > "$recovery_directory/restore-roles.sql"
"$P/psql" -X "${restore_endpoint[@]}" -d postgres -v ON_ERROR_STOP=1 -f "$recovery_directory/restore-roles.sql" >/dev/null
"$P/createdb" "${restore_endpoint[@]}" --owner="$source_admin" "$database"
"$P/pg_restore" "${restore_endpoint[@]}" --single-transaction --exit-on-error \
  --dbname="$database" "$recovery_directory/database.dump"

# Canonical row fingerprints compare all persisted domain tables and the
# fixture/migration ledger. Only synthetic counts and hashes leave the queries.
fingerprint_database() {
  "$P/psql" -X "$@" -d "$database" -Atq -F '|' -v ON_ERROR_STOP=1 <<'SQL'
SELECT format(
    'SELECT %L, count(*), encode(sha256(convert_to(coalesce(string_agg(to_jsonb(row_data)::text, chr(10) ORDER BY to_jsonb(row_data)::text), ''''), ''UTF8'')), ''hex'') FROM %I.%I AS row_data;',
    table_schema || '.' || table_name, table_schema, table_name
)
FROM information_schema.tables
WHERE table_type = 'BASE TABLE'
  AND (table_schema = 'genesis' OR (
      table_schema = 'public'
      AND table_name IN ('lab_marker', 'genesis_migration_lab_marker', 'genesis_lab_migrations')
  ))
ORDER BY table_schema, table_name
\gexec
SQL
}

fingerprint_database "${source_endpoint[@]}" > "$recovery_directory/source.rows"
fingerprint_database "${restore_endpoint[@]}" > "$recovery_directory/restore.rows"
cmp "$recovery_directory/source.rows" "$recovery_directory/restore.rows"
printf 'PASS exact counts and canonical fingerprints of %s tables\n' "$(wc -l < "$recovery_directory/source.rows")"

# pg_dump --schema-only includes object definitions, indexes, policies and ACLs.
# Strip only pg_dump's per-invocation random safety guard and retain all DDL.
dump_schema() {
  "$P/pg_dump" "$@" --schema-only "$database" | sed -E '/^\\(un)?restrict[[:space:]]/d'
}
dump_schema "${source_endpoint[@]}" > "$recovery_directory/source.schema"
dump_schema "${restore_endpoint[@]}" > "$recovery_directory/restore.schema"
cmp "$recovery_directory/source.schema" "$recovery_directory/restore.schema"
echo 'PASS exact restored schema, ownership, permissions and policies'

fingerprint_roles() {
  "$P/psql" -X "$@" -d "$database" -Atq -F '|' -v ON_ERROR_STOP=1 <<'SQL'
SELECT rolname, rolsuper, rolinherit, rolcreaterole, rolcreatedb,
       rolcanlogin, rolreplication, rolbypassrls, rolconnlimit, rolvaliduntil
FROM pg_roles
WHERE rolname IN (
    'genesis_app', 'genesis_auth', 'genesis_token_check', 'genesis_token_revoke', 'genesis_identity_issuer',
    'mt_app', 'mt_auth', 'mt_identity_maintenance',
    'genesis_identity_maintenance', 'genesis_identity_cleanup', 'genesis_alpha_auth', 'genesis_alpha_issuer',
    'genesis_prod_storage_owner', 'genesis_prod_identity_api', 'genesis_prod_lookup', 'genesis_prod_issuer', 'genesis_prod_context_api', 'genesis_prod_revoker', 'genesis_prod_stepup_issuer', 'genesis_prod_lifecycle_revoker', 'genesis_prod_add_issuer', 'genesis_prod_bearer_api','genesis_prod_entry_api'
)
ORDER BY rolname;

SELECT parent_role.rolname, member_role.rolname, grantor_role.rolname,
       membership.admin_option, membership.inherit_option, membership.set_option
FROM pg_auth_members AS membership
JOIN pg_roles AS parent_role ON parent_role.oid = membership.roleid
JOIN pg_roles AS member_role ON member_role.oid = membership.member
JOIN pg_roles AS grantor_role ON grantor_role.oid = membership.grantor
WHERE member_role.rolname IN ('mt_app', 'mt_auth', 'genesis_token_check', 'genesis_token_revoke', 'genesis_identity_issuer',
    'mt_identity_maintenance', 'genesis_identity_maintenance', 'genesis_identity_cleanup', 'genesis_alpha_auth', 'genesis_alpha_issuer',
    'genesis_prod_storage_owner', 'genesis_prod_identity_api', 'genesis_prod_lookup', 'genesis_prod_issuer', 'genesis_prod_context_api', 'genesis_prod_revoker', 'genesis_prod_stepup_issuer', 'genesis_prod_lifecycle_revoker', 'genesis_prod_add_issuer', 'genesis_prod_bearer_api','genesis_prod_entry_api')
    OR parent_role.rolname IN ('genesis_prod_storage_owner', 'genesis_prod_identity_api', 'genesis_prod_lookup', 'genesis_prod_issuer', 'genesis_prod_context_api', 'genesis_prod_revoker', 'genesis_prod_stepup_issuer', 'genesis_prod_lifecycle_revoker', 'genesis_prod_add_issuer', 'genesis_prod_bearer_api','genesis_prod_entry_api')
ORDER BY parent_role.rolname, member_role.rolname;
SQL
}
fingerprint_roles "${source_endpoint[@]}" > "$recovery_directory/source.roles"
fingerprint_roles "${restore_endpoint[@]}" > "$recovery_directory/restore.roles"
cmp "$recovery_directory/source.roles" "$recovery_directory/restore.roles"
echo 'PASS restored login/definer role attributes and runtime memberships'

# The same real least-privilege denial and scoped-auth tests must pass after restore.
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/security-definers.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/login-security.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/identity-maintenance-security.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-identity-storage.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-identity-onboarding.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-identity-namespace.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-identity-authentication.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-stepup-evidence.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-authority-reduction.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-add-registration.sql
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 -f test/prod-entry-capability.sql
# Exercise actual restored originals and their receipt under the runtime role.
"$P/psql" -X "${restore_endpoint[@]}" -d "$database" -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
SET LOCAL ROLE mt_app;
DO $$
BEGIN
    PERFORM set_config('app.owner_id', 'fba009a3-bdc3-4675-8217-61c259bca6ee', true);
    IF NOT EXISTS (
        SELECT 1
        FROM genesis.originals AS original
        JOIN genesis.operation_receipts AS receipt
          ON receipt.owner_id = original.owner_id AND receipt.session_id = original.session_id
        WHERE encode(original.original_sha256, 'hex') =
                  '2221fc8cbc84e777839f523fe8e342682998cba53b73f5a3cb057aa8967f31dc'
          AND receipt.change_seq = original.archive_seq
    ) THEN
        RAISE EXCEPTION 'restored original or durable receipt inaccessible to owner';
    END IF;
    PERFORM set_config('app.owner_id', 'fba009a3-bdc3-4675-8217-61c259bca6ef', true);
    IF EXISTS (SELECT 1 FROM genesis.originals LIMIT 1) THEN
        RAISE EXCEPTION 'restored foreign original visible';
    END IF;
END;
$$;
RESET ROLE;
ROLLBACK;
\echo PASS restored exact original and receipt accessible only to owner
SQL

# A truncated custom backup must be rejected; never treat an incomplete
# restore as recovered. Use a second empty database in the disposable cluster.
"$P/createdb" "${restore_endpoint[@]}" --owner="$source_admin" mt_genesis_corrupt_restore
head -c 1024 "$recovery_directory/database.dump" > "$recovery_directory/truncated.dump"
if "$P/pg_restore" "${restore_endpoint[@]}" --single-transaction --exit-on-error \
  --dbname=mt_genesis_corrupt_restore "$recovery_directory/truncated.dump"; then
  echo 'Truncated archive unexpectedly restored.' >&2
  exit 1
fi
objects=$("$P/psql" -X "${restore_endpoint[@]}" -d mt_genesis_corrupt_restore -At -v ON_ERROR_STOP=1 \
  -c "SELECT count(*) FROM pg_namespace WHERE nspname = 'genesis'")
[[ "$objects" == 0 ]] || { echo 'Failed restore left a partial genesis schema.' >&2; exit 1; }
echo 'PASS rejected truncated backup with no partial genesis schema'
echo 'PASS fresh-cluster backup and restore, without a production database' 
