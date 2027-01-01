#!/usr/bin/env bash
# Isolated Debian 13/x86_64 synthetic test environment, no sudo or system installation.
# Official Debian archive signatures verified by APT, downloaded package bytes checked against pinned manifest.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
[[ $(uname -m) == x86_64 ]] || { echo 'This native lab lock is Debian x86_64 only.' >&2; exit 1; }
T=/tmp/mt-toolchain; A=/tmp/mt-apt
mkdir -p "$A/lists/partial" "$A/cache/archives/partial" "$A/download" "$T"
cat > "$A/snapshot.list" <<'LIST'
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian/20261221T000000Z/ trixie main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian/20261221T000000Z/ trixie-updates main
deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg check-valid-until=no] https://snapshot.debian.org/archive/debian-security/20261221T000000Z/ trixie-security main
LIST
opts=(-o "Dir::State::lists=$A/lists" -o "Dir::Cache=$A/cache" -o "Dir::Etc::sourcelist=$A/snapshot.list" -o 'Dir::Etc::sourceparts=-' -o Acquire::Check-Valid-Until=false)
apt-get "${opts[@]}" update
cd "$A/download"
missing=()
while IFS=$'\t' read -r name version arch sha filename; do
 if [[ -f $filename ]]; then echo "$sha  $filename" | sha256sum -c --status || { echo "Bad cached checksum: $filename" >&2; exit 1; }
 else missing+=("$name=$version"); fi
done < "$ROOT/scripts/debian-packages.tsv"
if ((${#missing[@]})); then apt-get "${opts[@]}" download "${missing[@]}"; fi
while IFS=$'\t' read -r name version arch sha filename; do
 echo "$sha  $filename" | sha256sum -c --status || { echo "Bad checksum: $filename" >&2; exit 1; }
 dpkg-deb -x "$filename" "$T"
done < "$ROOT/scripts/debian-packages.tsv"
# Debian package configuration is absolute. Relocate package-db fields inside /tmp only.
if [[ -L $T/usr/lib/ghc/lib/package.conf.d ]];then rm "$T/usr/lib/ghc/lib/package.conf.d";fi
ln -sfn "$T/var/lib/ghc/package.conf.d" "$T/usr/lib/ghc/lib/package.conf.d"
python3 - <<'PY'
from pathlib import Path
r=Path('/tmp/mt-toolchain')
for p in (r/'var/lib/ghc/package.conf.d').glob('*.conf'):
 s=p.read_text();s=s.replace('/usr/lib/ghc/','/tmp/mt-toolchain/usr/lib/ghc/').replace('/usr/lib/haskell-packages/','/tmp/mt-toolchain/usr/lib/haskell-packages/');p.write_text(s)
PY
export LD_LIBRARY_PATH="$T/usr/lib/x86_64-linux-gnu"
"$T/usr/lib/ghc/bin/ghc-pkg" --global-package-db="$T/var/lib/ghc/package.conf.d" recache
"$T/usr/lib/ghc/bin/ghc" -B"$T/usr/lib/ghc/lib" --version
"$T/usr/lib/postgresql/17/bin/postgres" --version

# libLLVM is loaded lazily by PostgreSQL's JIT plugin, so --version
# alone did not catch a missing transitive dependency on a clean runner.
jit_dependencies=$(ldd "$T/usr/lib/postgresql/17/lib/llvmjit.so")
if grep -q 'not found' <<< "$jit_dependencies"; then
  echo 'Missing native PostgreSQL LLVM JIT dependency.' >&2; exit 1
fi
grep -Fq "libz3.so.4 => $T/usr/lib/x86_64-linux-gnu/libz3.so.4" <<< "$jit_dependencies"
echo 'Verified native PostgreSQL LLVM JIT transitive dependency closure.'
