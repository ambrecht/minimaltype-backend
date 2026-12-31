#!/usr/bin/env bash
# Deterministic collision against a synthetic loopback listener. No real data.
set -euo pipefail
cd "$(dirname "$0")/.."
T=/tmp/mt-toolchain
P=$T/usr/lib/postgresql/17/bin
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
source scripts/restore-lab-listener.sh
R=$(mktemp -d /tmp/mt-restore-port-test.XXXXXX)
source_admin=$(id -un)
blocker=
cleanup() {
  for directory in "$R/source" "$R/restore"; do
    if [[ -d "$directory/cluster" ]]; then
      "$P/pg_ctl" -D "$directory/cluster" -m immediate -w stop >/dev/null 2>&1 || true
    fi
  done
  if [[ -n "$blocker" ]]; then kill "$blocker" 2>/dev/null || true; fi
  rm -rf "$R"
}
trap cleanup EXIT
for directory in "$R/source" "$R/restore"; do
  mkdir -m 700 "$directory"
  "$P/initdb" -D "$directory/cluster" -L "$T/usr/share/postgresql/17" \
    --no-locale -E UTF8 --auth-local=trust --auth-host=reject >/dev/null
  printf '%s\n' 'host all all 127.0.0.1/32 trust' 'host all all 0.0.0.0/0 reject' \
    'host all all ::0/0 reject' > "$directory/cluster/pg_hba.conf"
done
source_port=$(start_synthetic_restore_listener "$P" "$R/source/cluster" "$R/source" "$source_admin")
source_endpoint=(-h 127.0.0.1 -p "$source_port" -U "$source_admin")
"$P/createdb" "${source_endpoint[@]}" synthetic_restore
"$P/psql" -X "${source_endpoint[@]}" -d synthetic_restore -v ON_ERROR_STOP=1 <<'SQL' >/dev/null
CREATE TABLE originals (id integer primary key, original text not null);
INSERT INTO originals VALUES (1,E'  Synthetischer Gedanke é 🪶\r\nzweite Zeile  ');
SQL
"$P/pg_dump" "${source_endpoint[@]}" --format=custom --file="$R/backup.dump" synthetic_restore

# Hold a kernel-assigned port throughout the test. The first restore attempt
# is intentionally directed here; no potentially unrelated port is disturbed.
python3 -u - "$R/occupied-port" <<'PY' &
import socket, sys, pathlib, time
with socket.socket() as listener:
    listener.bind(("127.0.0.1", 0))
    listener.listen(1)
    pathlib.Path(sys.argv[1]).write_text(str(listener.getsockname()[1]))
    time.sleep(120)
PY
blocker=$!
for i in $(seq 1 50); do
  [[ -s "$R/occupied-port" ]] && break
  sleep 0.1
done
occupied_port=$(cat "$R/occupied-port")
# The optional first test candidate forces one genuine bind failure, then
# the unmodified OS-assigned selector is used by the next attempt.
restore_port=$(start_synthetic_restore_listener "$P" "$R/restore/cluster" "$R/restore" "$source_admin" "$occupied_port")
[[ "$restore_port" != "$occupied_port" ]]
grep -Fq 'Address already in use' "$R/restore/restore-server-1.log"
restore_endpoint=(-h 127.0.0.1 -p "$restore_port" -U "$source_admin")
"$P/createdb" "${restore_endpoint[@]}" synthetic_restore
"$P/pg_restore" "${restore_endpoint[@]}" --single-transaction --exit-on-error \
  --dbname=synthetic_restore "$R/backup.dump"
fingerprint() {
  "$P/psql" -X "$@" -d synthetic_restore -At -v ON_ERROR_STOP=1 \
    -c "SELECT id, encode(sha256(convert_to(original,'UTF8')),'hex') FROM originals ORDER BY id"
}
fingerprint "${source_endpoint[@]}" > "$R/source.sha"
fingerprint "${restore_endpoint[@]}" > "$R/restore.sha"
cmp "$R/source.sha" "$R/restore.sha"
kill -0 "$blocker"
echo 'PASS occupied synthetic restore port retried; exact original restored; blocker untouched'
