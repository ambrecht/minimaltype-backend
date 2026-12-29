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
(( migration_count >= 11 )) || { echo 'Hosted migration absent.' >&2; exit 1; }
export ALPHA_APP_PASSWORD ALPHA_AUTH_PASSWORD
ALPHA_APP_PASSWORD=$(read_secret alpha_app.password)
ALPHA_AUTH_PASSWORD=$(read_secret alpha_auth.password)

# All migrations run in this one database session, under a session advisory
# lock. Existing migration files control their own SQL transactions; the
# separately committed pending record forbids replay on interruption.
{
    cat <<'SQL'
SELECT pg_advisory_lock(426142930001);
SELECT to_regclass('public.alpha_deployment_marker') IS NULL AS new_deployment \gset
\if :new_deployment
    DO $$ BEGIN
        IF EXISTS (SELECT 1 FROM information_schema.tables
            WHERE table_schema NOT IN ('pg_catalog', 'information_schema'))
            OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN
                ('genesis_app', 'genesis_auth', 'genesis_alpha_auth', 'alpha_app', 'alpha_auth'))
        THEN RAISE EXCEPTION 'Refusing non-empty or foreign database'; END IF;
    END $$;
    BEGIN;
    CREATE TABLE public.alpha_deployment_marker (
        marker text PRIMARY KEY CHECK(marker = 'MINIMALTYPE_ALPHA_01_DEDICATED')
    );
    INSERT INTO public.alpha_deployment_marker VALUES ('MINIMALTYPE_ALPHA_01_DEDICATED');
    CREATE TABLE public.alpha_migrations (
        position integer PRIMARY KEY CHECK(position>0),
        filename text NOT NULL UNIQUE,
        sha256 text NOT NULL CHECK(sha256 ~ '^[0-9a-f]{64}$'),
        status text NOT NULL CHECK(status IN ('pending', 'applied'))
    );
    REVOKE ALL ON public.alpha_deployment_marker, public.alpha_migrations FROM PUBLIC;
    REVOKE CONNECT, TEMPORARY ON DATABASE mt_genesis_alpha FROM PUBLIC;
    REVOKE CREATE ON SCHEMA public FROM PUBLIC;
    CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS;
    CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS;
    COMMIT;
\endif
DO $$ BEGIN
    IF (SELECT count(*) FROM public.alpha_deployment_marker
        WHERE marker='MINIMALTYPE_ALPHA_01_DEDICATED') <> 1
    OR EXISTS (SELECT 1 FROM public.alpha_migrations WHERE status <> 'applied')
    THEN RAISE EXCEPTION 'Invalid marker or incomplete migration; manual review required'; END IF;
END $$;
SQL
    # Verify the entire persisted history before executing any new DDL.
    # An interrupted, gapped, future or tampered ledger must remain untouched.
    printf '%s\n' 'CREATE TEMP TABLE expected_alpha_manifest(position integer PRIMARY KEY, filename text NOT NULL, sha256 text NOT NULL);'
    position=0
    while read -r digest filename; do
        position=$((position+1))
        printf "INSERT INTO expected_alpha_manifest VALUES (%s, '%s', '%s');\n" "$position" "$filename" "$digest"
    done < manifest.sha256
    cat <<'SQL_PREFLIGHT'
DO $$ BEGIN
    IF (SELECT count(*) FROM public.alpha_migrations) <>
       (SELECT coalesce(max(position),0) FROM public.alpha_migrations)
       OR EXISTS (
           SELECT 1
           FROM public.alpha_migrations AS applied
           LEFT JOIN pg_temp.expected_alpha_manifest AS expected USING(position)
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
SELECT NOT EXISTS(SELECT 1 FROM public.alpha_migrations WHERE position=$position) AS not_applied \\gset
\\if :not_applied
    INSERT INTO public.alpha_migrations VALUES ($position, '$filename', '$digest', 'pending');
    \\i /release/migrations/$filename
    UPDATE public.alpha_migrations SET status='applied' WHERE position=$position;
\\endif
DO \$\$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.alpha_migrations WHERE position=$position
        AND filename='$filename' AND sha256='$digest' AND status='applied')
    THEN RAISE EXCEPTION 'Migration history differs from manifest'; END IF;
END \$\$;
SQL
    done < manifest.sha256
    cat <<SQL
DO \$\$ BEGIN
    IF (SELECT count(*) FROM public.alpha_migrations) <> $migration_count
    THEN RAISE EXCEPTION 'Unknown migration history entry'; END IF;
END \$\$;
SQL
    cat <<'SQL'
\getenv app_password ALPHA_APP_PASSWORD
\getenv auth_password ALPHA_AUTH_PASSWORD
SELECT NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='alpha_app') AS create_app \gset
SELECT NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='alpha_auth') AS create_auth \gset
\if :create_app
    CREATE ROLE alpha_app LOGIN IN ROLE genesis_app PASSWORD :'app_password';
\endif
\if :create_auth
    CREATE ROLE alpha_auth LOGIN IN ROLE genesis_alpha_auth PASSWORD :'auth_password';
\endif
GRANT CONNECT ON DATABASE mt_genesis_alpha TO alpha_app, alpha_auth;
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN ('alpha_app', 'alpha_auth') AND
        (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb OR rolreplication OR NOT rolcanlogin))
    OR NOT pg_has_role('alpha_app','genesis_app','MEMBER')
    OR NOT pg_has_role('alpha_auth','genesis_alpha_auth','MEMBER')
    OR pg_has_role('alpha_auth','genesis_auth','MEMBER')
    OR pg_has_role('alpha_auth','genesis_app','MEMBER')
    OR pg_has_role('alpha_app','genesis_alpha_auth','MEMBER')
    OR pg_has_role('alpha_app','genesis_auth','MEMBER')
    THEN RAISE EXCEPTION 'Unsafe alpha role configuration'; END IF;
END $$;
SELECT pg_advisory_unlock(426142930001);
SQL
# psql errors may contain source lines including a role-password statement.
# Keep all detailed output private and report only a fixed failure message.
} | psql_alpha -q >/dev/null 2>&1 || { echo 'Alpha migration/role validation failed; inspect ledger privately.' >&2; exit 1; }
# Prove current secret files actually authenticate as the distinct runtime roles.
PGPASSWORD=$ALPHA_APP_PASSWORD PGUSER=alpha_app psql_alpha -qAtc 'SELECT 1' >/dev/null
PGPASSWORD=$ALPHA_AUTH_PASSWORD PGUSER=alpha_auth psql_alpha -qAtc 'SELECT 1' >/dev/null
printf 'Verified %s Alpha migration entries and both runtime logins.\n' "$migration_count"
