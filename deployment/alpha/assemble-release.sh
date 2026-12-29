#!/bin/bash
# Run only on a trusted Linux-amd64 CI builder, never on the 2GB host.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -m) == x86_64 && ! -e release && ! -e release.tar.gz ]] || exit 1
commit=$(git rev-parse HEAD)
[[ -z $(git status --porcelain) ]] || { echo 'Build requires an exact clean source tree.' >&2; exit 1; }
image="minimaltype-alpha:$commit"
postgres_image='postgres:17.12-trixie@sha256:6114b760ee2297b648beb51c25a7beb32c5096e4a7c20d9f74191a58f6206934'
mkdir release
# Release root contains an explicit allowlist; no source tree or test state.
cp -r deployment/alpha/{compose.yaml,bin,nginx,systemd} release/
cp -r migrations release/
cp docs/ALPHA01_{DEPLOYMENT,OPERATIONS,BACKUP_RESTORE}.md release/
docker build --platform linux/amd64 --label "org.opencontainers.image.revision=$commit" \
    -f deployment/alpha/Dockerfile -t "$image" .
docker pull --platform linux/amd64 "$postgres_image"
# Prove runtime dependencies resolve and only the hosted executable shipped.
docker run --rm --entrypoint /bin/sh "$image" -ec '
  test -x /usr/local/bin/minimaltype-alpha
  test ! -e /usr/local/bin/minimaltype-mvp-lab
  dependencies=$(ldd /usr/local/bin/minimaltype-alpha)
  ! printf "%s\n" "$dependencies" | grep "not found"
  test "$(id -u)" = 10001
'
container=$(docker create "$image")
trap 'docker rm "$container" >/dev/null' EXIT
docker cp "$container:/usr/local/bin/minimaltype-alpha" release/minimaltype-alpha-linux-amd64
docker rm "$container" >/dev/null
trap - EXIT
file release/minimaltype-alpha-linux-amd64 | grep 'ELF 64-bit LSB.*x86-64'
docker save "$image" | gzip -n > release/runtime-image.tar.gz
image_id=$(docker image inspect --format '{{.Id}}' "$image")
python3 - "$commit" "$image" "$image_id" "$postgres_image" <<'PY'
import json
import pathlib
import sys
commit, image, image_id, postgres_image = sys.argv[1:]
manifest = {
    'format': 1,
    'mode': 'hosted-alpha-release-candidate',
    'backendCommit': commit,
    'platform': 'linux/amd64',
    'compiler': 'GHC 9.10.3',
    'runtimeImage': image,
    'runtimeImageId': image_id,
    'databaseImage': postgres_image,
    'requiresSeparateDeploymentApproval': True,
}
pathlib.Path('release/ALPHA01_RELEASE_MANIFEST.json').write_text(json.dumps(manifest, indent=2) + '\n')
PY
(cd release && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS && sha256sum -c SHA256SUMS >/dev/null)
tar -C release -czf release.tar.gz .
sha256sum release.tar.gz > release.tar.gz.sha256
