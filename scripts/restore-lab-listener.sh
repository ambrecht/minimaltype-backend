#!/usr/bin/env bash
# Concrete listener setup for fresh, disposable restore clusters only.
# Source from the synthetic restore drill or its collision regression.
select_restore_port() {
  python3 - <<'PYPORT'
import socket
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
    listener.bind(("127.0.0.1", 0))
    print(listener.getsockname()[1])
PYPORT
}

start_synthetic_restore_listener() {
  local pg_bin="$1" restore_cluster="$2" recovery_directory="$3" source_admin="$4"
  # The optional first candidate is used only by the synthetic collision regression.
  local first_candidate="${5:-}" attempt restore_port startup_log observed_directory
  [[ "$restore_cluster" == "$recovery_directory/cluster" &&
     -d "$restore_cluster" && -O "$restore_cluster" && ! -L "$restore_cluster" ]] || return 1
  # The OS chooses a free candidate. The reservation must be released before
  # PostgreSQL binds, so a collision remains possible: retry only that failure.
  for attempt in 1 2 3; do
    if [[ "$attempt" == 1 && -n "$first_candidate" ]]; then
      restore_port=$first_candidate
    else
      restore_port=$(select_restore_port)
    fi
    [[ "$restore_port" =~ ^[0-9]{1,5}$ ]] && (( 10#$restore_port >= 1024 && 10#$restore_port <= 65535 )) || return 1
    startup_log="$recovery_directory/restore-server-$attempt.log"

    if LC_ALL=C "$pg_bin/pg_ctl" -D "$restore_cluster" -l "$startup_log" \
      -o "-k '' -h 127.0.0.1 -p $restore_port" -w start >&2; then
      observed_directory=$("$pg_bin/psql" -X -h 127.0.0.1 -p "$restore_port" -U "$source_admin" \
        -d postgres -At -v ON_ERROR_STOP=1 -c 'SHOW data_directory')
      [[ "$observed_directory" == "$restore_cluster" ]] || {
        echo 'Restore endpoint does not belong to the synthetic restore cluster.' >&2
        return 1
      }
      echo 'Verified dedicated restore listener and cluster identity.' >&2
      printf '%s\n' "$restore_port"
      return 0
    fi

    # Synthetic startup log only; report before cleanup, never retry unrelated failures.
    if [[ -f "$startup_log" ]]; then tail -n 30 "$startup_log" >&2; fi
    if "$pg_bin/pg_ctl" -D "$restore_cluster" status >/dev/null 2>&1 ||
       ! grep -Fq 'Address already in use' "$startup_log"; then
      return 1
    fi
    echo 'Synthetic restore port became occupied; selecting another loopback port.' >&2
  done
  echo 'Could not obtain an isolated restore listener after three attempts.' >&2
  return 1
}
