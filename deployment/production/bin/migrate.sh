#!/bin/bash
# The ledger is independent of the lab ledger and rejects interrupted replay.
source /release/bin/db-client.sh
cd /release/migrations
check_database_target
[[ $(awk '{print $2}' manifest.sha256) == $(find . -maxdepth 1 -name '*.sql' -type f -printf '%f\n' | sort) ]] || exit 1
sha256sum --strict -c manifest.sha256
migration_count=0
while read -r digest filename; do
    migration_count=$((migration_count + 1))
    [[ $digest =~ ^[0-9a-f]{64}$ && $filename =~ ^[0-9]{3}_[a-z0-9_.]+\.sql$ &&
       ${filename:0:3} == "$(printf '%03d' "$migration_count")" ]] || exit 1
done < manifest.sha256
(( migration_count >= 25 )) || { echo 'Production entry migration absent.' >&2; exit 1; }
export STAGE_APP_PASSWORD STAGE_BEARER_PASSWORD STAGE_ENTRY_PASSWORD
STAGE_APP_PASSWORD=$(read_secret prod_app.password)
STAGE_BEARER_PASSWORD=$(read_secret prod_bearer.password)
STAGE_ENTRY_PASSWORD=$(read_secret prod_entry.password)
# All migrations run in this one database session, under a session advisory
# lock. Existing migration files control their own SQL transactions; the
# separately committed pending record forbids replay on interruption.
{
    cat <<'SQL'
SELECT pg_advisory_lock(426142930002);
SELECT set_config('minimaltype.runtime_marker', :'runtime_marker', false);
SELECT to_regclass('public.prod_stage_marker') IS NULL AS new_deployment \gset
\if :new_deployment
    DO $$ BEGIN
        IF EXISTS (SELECT 1 FROM information_schema.tables
            WHERE table_schema NOT IN ('pg_catalog', 'information_schema'))
            OR EXISTS (SELECT 1 FROM pg_roles WHERE rolcanlogin AND rolname <> 'prod_stage_admin')
            OR EXISTS (SELECT 1 FROM pg_database WHERE datname NOT IN ('postgres','template0','template1',current_database()))
            OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN
                ('genesis_app', 'genesis_auth', 'genesis_alpha_auth', 'alpha_app', 'alpha_auth', 'prod_stage_app', 'prod_stage_bearer', 'prod_stage_entry'))
        THEN RAISE EXCEPTION 'Refusing non-empty or foreign database'; END IF;
    END $$;
    BEGIN;
    CREATE TABLE public.prod_stage_marker (
        marker text PRIMARY KEY CHECK(marker = :'runtime_marker')
    );
    INSERT INTO public.prod_stage_marker VALUES (current_setting('minimaltype.runtime_marker'));
    CREATE TABLE public.stage_migrations (
        position integer PRIMARY KEY CHECK(position>0),
        filename text NOT NULL UNIQUE,
        sha256 text NOT NULL CHECK(sha256 ~ '^[0-9a-f]{64}$'),
        status text NOT NULL CHECK(status IN ('pending', 'applied'))
    );
    REVOKE ALL ON public.prod_stage_marker, public.stage_migrations FROM PUBLIC;
    REVOKE CONNECT, TEMPORARY ON DATABASE :"runtime_database" FROM PUBLIC;
    REVOKE CREATE ON SCHEMA public FROM PUBLIC;
    CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS;
    CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS;
    COMMIT;
\endif
DO $$ BEGIN
    IF (SELECT count(*) FROM public.prod_stage_marker
        WHERE marker=current_setting('minimaltype.runtime_marker')) <> 1
    OR EXISTS (SELECT 1 FROM public.stage_migrations WHERE status <> 'applied')
    THEN RAISE EXCEPTION 'Invalid marker or incomplete migration; manual review required'; END IF;
END $$;
SQL
    # Verify the entire persisted history before executing any new DDL.
    # An interrupted, gapped, future or tampered ledger must remain untouched.
    printf '%s\n' 'CREATE TEMP TABLE expected_stage_manifest(position integer PRIMARY KEY, filename text NOT NULL, sha256 text NOT NULL);'
    position=0
    while read -r digest filename; do
        position=$((position+1))
        printf "INSERT INTO expected_stage_manifest VALUES (%s, '%s', '%s');\n" "$position" "$filename" "$digest"
    done < manifest.sha256
    cat <<'SQL_PREFLIGHT'
DO $$ BEGIN
    IF (SELECT count(*) FROM public.stage_migrations) <>
       (SELECT coalesce(max(position),0) FROM public.stage_migrations)
       OR EXISTS (
           SELECT 1
           FROM public.stage_migrations AS applied
           LEFT JOIN pg_temp.expected_stage_manifest AS expected USING(position)
           WHERE expected.position IS NULL OR applied.filename <> expected.filename
              OR applied.sha256 <> expected.sha256 OR applied.status <> 'applied'
       )
    THEN RAISE EXCEPTION 'Invalid migration history prefix'; END IF;
END $$;
SQL_PREFLIGHT
    position=0
    while read -r digest filename; do
        position=$((position+1))
        # filename/hash/position were validated before generating SQL.
        cat <<SQL
SELECT NOT EXISTS(SELECT 1 FROM public.stage_migrations WHERE position=$position) AS not_applied \\gset
\\if :not_applied
    INSERT INTO public.stage_migrations VALUES ($position, '$filename', '$digest', 'pending');
    \\i /release/migrations/$filename
    UPDATE public.stage_migrations SET status='applied' WHERE position=$position;
\\endif
DO \$\$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.stage_migrations WHERE position=$position
        AND filename='$filename' AND sha256='$digest' AND status='applied')
    THEN RAISE EXCEPTION 'Migration history differs from manifest'; END IF;
END \$\$;
SQL
    done < manifest.sha256
    cat <<SQL
DO \$\$ BEGIN
    IF (SELECT count(*) FROM public.stage_migrations) <> $migration_count
    THEN RAISE EXCEPTION 'Unknown migration history entry'; END IF;
END \$\$;
SQL
    cat <<'SQL'
\getenv app_password STAGE_APP_PASSWORD
\getenv bearer_password STAGE_BEARER_PASSWORD
\getenv entry_password STAGE_ENTRY_PASSWORD
SELECT NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='prod_stage_app') AS create_app \gset
SELECT NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='prod_stage_bearer') AS create_bearer \gset
SELECT NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='prod_stage_entry') AS create_entry \gset
\if :create_app
    CREATE ROLE prod_stage_app LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'app_password';
    GRANT genesis_app,genesis_prod_context_api TO prod_stage_app WITH INHERIT TRUE, SET FALSE;
\endif
\if :create_bearer
    CREATE ROLE prod_stage_bearer LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'bearer_password';
    GRANT genesis_prod_bearer_api TO prod_stage_bearer WITH INHERIT TRUE, SET FALSE;
\endif
\if :create_entry
    CREATE ROLE prod_stage_entry LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'entry_password';
    GRANT genesis_prod_entry_api,genesis_prod_lifecycle_api TO prod_stage_entry WITH INHERIT TRUE, SET FALSE;
\endif
\i /release/bin/verify-roles.sql
GRANT CONNECT ON DATABASE :"runtime_database" TO prod_stage_app, prod_stage_bearer, prod_stage_entry;
GRANT SELECT ON public.prod_stage_marker TO prod_stage_app, prod_stage_bearer, prod_stage_entry;
SELECT pg_advisory_unlock(426142930002);
SQL
} 2>/dev/null | psql_stage -q --set="runtime_database=$runtime_database" --set="runtime_marker=$runtime_marker" >/dev/null 2>&1 || { echo 'Migration/role validation failed; inspect private ledger.' >&2; exit 1; }
# Prove current secret files authenticate on the restricted runtime roles.
PGPASSWORD=$STAGE_APP_PASSWORD PGUSER=prod_stage_app psql_stage -qAtc 'SELECT 1' >/dev/null
PGPASSWORD=$STAGE_BEARER_PASSWORD PGUSER=prod_stage_bearer psql_stage -qAtc 'SELECT 1' >/dev/null
PGPASSWORD=$STAGE_ENTRY_PASSWORD PGUSER=prod_stage_entry psql_stage -qAtc 'SELECT 1' >/dev/null
printf 'Verified %s %s migration entries and all three restricted runtime logins.\n' "$migration_count" "$runtime_profile"
