#!/usr/bin/env bash
# Real isolated hosted runtime test. No production config is accepted.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 1 ]] || { echo 'usage: test-hosted-alpha.sh <built-hosted-command> [arguments]' >&2; exit 2; }
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
state=$(mktemp -d /tmp/mt-alpha-test.XXXXXX)
cleanup() {
  if [[ -f "$state/postgres.log" ]]; then grep "ERROR:" "$state/postgres.log" | sed -E "s/(ERROR:).*/\1 [synthetic test diagnostic suppressed]/" || true; fi
  "$P/pg_ctl" -D "$state/db" -m fast -w stop >/dev/null 2>&1 || true
  rm -rf "$state"
}
trap cleanup EXIT
mkdir "$state/secrets"
chmod 700 "$state/secrets"
export MT_ALPHA_SECRET_DIR="$state/secrets"
export MT_ALPHA_DB_HOST=127.0.0.1 MT_ALPHA_BIND=127.0.0.1
read -r MT_ALPHA_HTTP_PORT MT_ALPHA_DB_PORT < <(python3 - <<'PY'
import socket
with socket.socket() as a, socket.socket() as b:
    a.bind(("127.0.0.1",0)); b.bind(("127.0.0.1",0))
    print(a.getsockname()[1],b.getsockname()[1])
PY
)
export MT_ALPHA_HTTP_PORT MT_ALPHA_DB_PORT
"$P/initdb" -D "$state/db" -L "$T/usr/share/postgresql/17" --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
# Test runtime roles use exactly the deployed SCRAM credential mechanism.
# Administrative fixture injection is restricted to this disposable loopback DB.
printf '%s\n' 'host all alpha_app,alpha_auth 127.0.0.1/32 scram-sha-256' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' 'host all all ::0/0 reject' > "$state/db/pg_hba.conf"
"$P/pg_ctl" -D "$state/db" -l "$state/postgres.log" -o "-k '' -h 127.0.0.1 -p $MT_ALPHA_DB_PORT" -w start >/dev/null
psql=("$P/psql" -X -q -h 127.0.0.1 -p "$MT_ALPHA_DB_PORT" -v ON_ERROR_STOP=1)
"${psql[@]}" -d postgres -c 'CREATE ROLE genesis_app NOLOGIN NOBYPASSRLS; CREATE ROLE genesis_auth NOLOGIN NOBYPASSRLS;'
"$P/createdb" -h 127.0.0.1 -p "$MT_ALPHA_DB_PORT" mt_genesis_alpha
(cd migrations && sha256sum --strict -c manifest.sha256)
while read -r _ migration; do
  "${psql[@]}" -d mt_genesis_alpha -f "migrations/$migration"
done < migrations/manifest.sha256
# This marker exists only in this freshly initialized disposable cluster.
"${psql[@]}" -d mt_genesis_alpha -c "
  CREATE TABLE public.prod_identity_fresh_lab_marker (
    marker text PRIMARY KEY CHECK(marker='GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY'));
  INSERT INTO public.prod_identity_fresh_lab_marker VALUES ('GENESIS_SYNTHETIC_PROD_STORAGE_FRESH_LAB_ONLY');
  REVOKE ALL ON public.prod_identity_fresh_lab_marker FROM PUBLIC;"
"${psql[@]}" -d mt_genesis_alpha -f test/prod-identity-storage.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-identity-onboarding.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-identity-namespace.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-identity-authentication.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-stepup-evidence.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-authority-reduction.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-add-registration.sql
"${psql[@]}" -d mt_genesis_alpha -f test/prod-entry-capability.sql
python3 - "$MT_ALPHA_SECRET_DIR" <<'PY' | "${psql[@]}" -d mt_genesis_alpha
from pathlib import Path
import secrets
import sys
root = Path(sys.argv[1])
for filename in ("alpha_app.password","alpha_auth.password","alpha_service.key","alpha_cursor.key"):
    value = secrets.token_hex(32)
    path = root / filename
    path.write_text(value+"\n")
    path.chmod(0o600)
    if filename.endswith(".password"):
        role = filename.removesuffix(".password")
        membership = "genesis_app" if role == "alpha_app" else "genesis_alpha_auth"
        print(f"CREATE ROLE {role} LOGIN NOBYPASSRLS IN ROLE {membership} PASSWORD '{value}';")
PY
if [[ -n ${MT_ALPHA_TEST_DRIVER:-} ]]; then
  "$MT_ALPHA_TEST_DRIVER" "$MT_ALPHA_SECRET_DIR" "$@"
else
  python3 test/hosted-alpha-http.py "$MT_ALPHA_SECRET_DIR" "$@"
fi
