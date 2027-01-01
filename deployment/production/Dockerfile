# syntax=docker/dockerfile:1
# The approved Linux-amd64 base is pinned to its platform-specific digest.
FROM debian:13-slim@sha256:110eb7328fd5fe79e6ffe98b9049db1d444f645f6978f5b3575aefdf998d4dea AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl gcc g++ binutils libc6-dev libgmp-dev libnuma-dev zlib1g-dev \
    make xz-utils libtinfo-dev libncurses-dev libffi-dev libpq-dev pkg-config git \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
RUN ./scripts/provision-stack.sh
ENV STACK_ROOT=/tmp/mt-stack-root
RUN test "$(/tmp/mt-stack-bin/stack --no-system-ghc --install-ghc --lock-file error-on-write exec -- ghc --numeric-version)" = 9.10.3 \
    && /tmp/mt-stack-bin/stack --no-system-ghc --install-ghc --lock-file error-on-write \
       build minimaltype-backend:exe:minimaltype-production-candidate --jobs 4 --copy-bins --local-bin-path /out \
    && strip /out/minimaltype-production-candidate

FROM debian:13-slim@sha256:110eb7328fd5fe79e6ffe98b9049db1d444f645f6978f5b3575aefdf998d4dea
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl libgmp10 libnuma1 zlib1g libpq5 libffi8 libtinfo6 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 10001 stage && useradd --system --uid 10001 --gid stage --no-create-home stage
COPY --from=build /out/minimaltype-production-candidate /usr/local/bin/minimaltype-production-candidate
COPY deployment/production/bin/healthcheck.sh /usr/local/bin/production-stage-healthcheck
USER 10001:10001

ENTRYPOINT ["/usr/local/bin/minimaltype-production-candidate"]
CMD ["+RTS", "-N1", "-M256m", "-RTS"]
