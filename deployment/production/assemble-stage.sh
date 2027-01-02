#!/bin/bash
# Exact source, disposable GitHub runner. Package only, never deploy.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_OS:-} == Linux && $(uname -m) == x86_64 ]] || exit 1
[[ ! -e production-stage-release && ! -e production-stage-release.tar.gz && -z $(git status --porcelain) ]] || exit 1
commit=$(git rev-parse HEAD)
image="minimaltype-production-stage:$commit"
postgres_image='postgres:17.12-trixie@sha256:6114b760ee2297b648beb51c25a7beb32c5096e4a7c20d9f74191a58f6206934'
# Build before staging archive products so they cannot enter build context.
docker build --platform linux/amd64 --label "org.opencontainers.image.revision=$commit" -f deployment/production/Dockerfile -t "$image" .
docker pull --platform linux/amd64 "$postgres_image"
docker run --rm --entrypoint /bin/sh "$image" -ec '
  test -x /usr/local/bin/minimaltype-production-candidate
  test ! -e /usr/local/bin/minimaltype-alpha
  test ! -e /usr/local/bin/minimaltype-mvp-lab
  dependencies=$(ldd /usr/local/bin/minimaltype-production-candidate)
  ! printf "%s\n" "$dependencies" | grep "not found"
  test "$(id -u)" = 10001
'
release=production-stage-release
mkdir "$release"
cp -r deployment/production/{compose.yaml,compose.production.yaml,bin,README.md,WEB-STAGE-RUNBOOK.md} "$release/"
cp -r migrations "$release/"
container=$(docker create "$image")
trap 'docker rm "$container" >/dev/null' EXIT
docker cp "$container:/usr/local/bin/minimaltype-production-candidate" "$release/minimaltype-production-candidate-linux-amd64"
docker rm "$container" >/dev/null
trap - EXIT
file "$release/minimaltype-production-candidate-linux-amd64" | grep 'ELF 64-bit LSB.*x86-64'
docker save "$image" | gzip -n > "$release/runtime-image.tar.gz"
image_id=$(docker image inspect --format '{{.Id}}' "$image")
python3 - "$release" "$commit" "$image" "$image_id" "$postgres_image" <<'PY'
import json, pathlib, sys
release, commit, image, image_id, postgres_image = sys.argv[1:]
manifest = {'format': 1, 'mode': 'isolated-production-stage-candidate', 'backendCommit': commit,
    'platform': 'linux/amd64', 'compiler': 'GHC 9.10.3', 'runtimeImage': image,
    'runtimeImageId': image_id, 'databaseImage': postgres_image, 'publicIngress': False,
    'requiresSeparateDeploymentApproval': True}
pathlib.Path(release, 'PRODUCTION_STAGE_MANIFEST.json').write_text(json.dumps(manifest, indent=2) + '\n')
PY
(cd "$release" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS && sha256sum -c SHA256SUMS >/dev/null)
tar -C "$release" -czf production-stage-release.tar.gz .
sha256sum production-stage-release.tar.gz > production-stage-release.tar.gz.sha256
