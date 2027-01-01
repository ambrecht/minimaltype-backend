#!/usr/bin/env bash
# Exact-source and actual child-failure cleanup regression. No real data.
set +x
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mode=()
if [[ ${1:-} == --target-stack ]]; then mode=(--target-stack); shift; fi
[[ $# == 2 && $1 =~ ^[a-f0-9]{40}$ && $2 =~ ^[a-f0-9]{64}$ ]] || exit 2
commit=$1
schema=$2
[[ "$(git rev-parse HEAD)" == "$commit" && -z "$(git status --porcelain --untracked-files=all)" ]] || exit 1
scratch=$(mktemp -d /tmp/mt-entry-guard-check.XXXXXX)
dirty=.entry-verifier-dirty-probe
[[ ! -e "$dirty" && ! -L "$dirty" ]] || exit 1
cleanup() { rm -f -- "$dirty"; rm -rf -- "$scratch"; }
trap cleanup EXIT
before=$(find /tmp -maxdepth 1 -type d -name 'mt-entry-verifier.*' -printf '%f\n' | sort)
denied() {
  if ./scripts/run-entry-verifier-lab.sh "${mode[@]}" --expected-commit "$1" --expected-contract-sha "$2" -- /bin/false >"$scratch/pin.log" 2>&1; then
    echo 'FAIL verifier harness accepted invalid source/schema pin' >&2
    exit 1
  fi
}
denied "$(printf '%040d' 0)" "$schema"
denied "$commit" "$(printf '%064d' 0)"
printf 'synthetic dirty source guard only\n' > "$dirty"
denied "$commit" "$schema"
rm -- "$dirty"
[[ -z "$(git status --porcelain --untracked-files=all)" ]] || exit 1
[[ "$(find /tmp -maxdepth 1 -type d -name 'mt-entry-verifier.*' -printf '%f\n' | sort)" == "$before" ]] || exit 1
echo 'PASS wrong source SHA, wrong schema SHA and dirty source refuse before allocation'

# Real dynamic fixture, driver intentionally fails after emitting a harmless
# synthetic sentinel. Harness must not echo any child output, and must prove
# role and private fixture cleanup even with unsuccessful child.
if ./scripts/run-entry-verifier-lab.sh "${mode[@]}" --expected-commit "$commit" --expected-contract-sha "$schema" \
     -- python3 -c 'print("SYNTHETIC_PRIVATE_CHILD_SENTINEL"); raise SystemExit(7)' >"$scratch/child.log" 2>&1; then
  echo 'FAIL verifier harness accepted failed child' >&2
  exit 1
fi
grep -Fq 'PASS dedicated synthetic entry listener and private descriptor ready' "$scratch/child.log"
grep -Fq 'PASS isolated verifier role cleanup, zero production group members' "$scratch/child.log"
grep -Fq 'PASS isolated verifier listener/cluster shutdown and private fixture removal' "$scratch/child.log"
if grep -Fq 'SYNTHETIC_PRIVATE_CHILD_SENTINEL' "$scratch/child.log"; then exit 1; fi
[[ "$(find /tmp -maxdepth 1 -type d -name 'mt-entry-verifier.*' -printf '%f\n' | sort)" == "$before" ]] || exit 1
echo 'PASS real failed trusted child rejected without output leakage; zero production members and no residual private fixture'
