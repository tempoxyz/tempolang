# syntax=docker/dockerfile:1.7
# The tempolang node image (scripts/node-image/README.md): the follower and
# the snapshot converter built from the committed seed (seed/tlc; no Rust in
# the build), tempo's release binary for the snapshot download only, and
# the scripts the entrypoint drives. From the repository root:
#   docker build -f scripts/node-image/Dockerfile -t tempolang-node .
# Base images are pinned by digest; the tempo release by its sha256.

ARG DEBIAN=debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

FROM ${DEBIAN} AS build
WORKDIR /opt/tempolang
COPY seed/ seed/
COPY src-tl/ src-tl/
COPY scripts/ scripts/
COPY build-fetch-live.sh build-mixnet-follow.sh ./
COPY tests/crypto/tlc.sh tests/crypto/tlc.sh
COPY tests/node/vectors/presto_genesis.txt.gz tests/node/vectors/moderato_genesis.txt.gz tests/node/vectors/
# the seed is the one its SHA256 file pins; then the full-state follower,
# the snapshot converter, and the live fetcher and its block fetcher, which
# scripts/node-follow/fetch-live.sh and src-tl/node/fetch.sh look for under
# target/ by their inputs' hash (and lock there): target/ is a link into
# /tmp, which the entrypoint fills from target.prebuilt, so the root file
# system can stay read-only
RUN cd seed && sha256sum -c SHA256 \
 && cd .. && mkdir -p bin \
 && STATE_FILES=full sh scripts/node-follow/build.sh "$PWD/tests/crypto/tlc.sh" bin/node_follow \
 && STATE_FILES=full DRIVER=src-tl/drivers/node_snapconv.tl sh scripts/node-follow/build.sh "$PWD/tests/crypto/tlc.sh" bin/node_snapconv \
 && { sh scripts/node-follow/fetch-live.sh > /dev/null 2>&1 || :; } \
 && { sh src-tl/node/fetch.sh > /dev/null 2>&1 || :; } \
 && test -n "$(ls target/fetch-live)" && test -n "$(ls target/fetch-blocks)" \
 && rm -f target/*/*.lock && chmod -R a+rX target && mv target target.prebuilt && ln -s /tmp/tl-target target

FROM ${DEBIAN}
ARG TEMPO_VERSION=1.19.1
ARG COMMIT=unknown
ADD --checksum=sha256:dc48656e6dbedebd23fa984363d0844cde71f3c193929abbb10f4dcf53d1efd1 \
    https://github.com/tempoxyz/tempo/releases/download/tempo%2Fv${TEMPO_VERSION}/tempo-v${TEMPO_VERSION}-x86_64-unknown-linux-gnu.tar.gz /tmp/tempo.tgz
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends busybox ca-certificates curl jq libudev1 > /dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && tar -xzf /tmp/tempo.tgz -C /tmp && mv /tmp/tempo-v${TEMPO_VERSION}-x86_64-unknown-linux-gnu /usr/local/bin/tempo && rm /tmp/tempo.tgz \
 && tempo --version \
 && groupadd -g 10001 tempolang && useradd -u 10001 -g 10001 -d /data -M -s /usr/sbin/nologin tempolang \
 && mkdir -p /data && chown 10001:10001 /data
COPY --from=build /opt/tempolang /opt/tempolang
RUN ln -s /opt/tempolang/scripts/node-image/entrypoint.sh /usr/local/bin/tempolang-node
ENV COMMIT=${COMMIT} NET=presto DATA_DIR=/data RPC_PORT=8545 STATUS_PORT=9100
USER 10001:10001
VOLUME /data
EXPOSE 8545 9100
ENTRYPOINT ["/usr/local/bin/tempolang-node"]
CMD ["follow"]
