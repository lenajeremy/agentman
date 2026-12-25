# The relay, and only the relay.
#
# This repository also holds the daemon (cmd/am) and the mobile app, but the
# relay is the one piece anyone deploys — the daemon runs on your own machine
# and the app runs on your phone. Building just this keeps the image tiny and
# makes self-hosting a single `docker build`.

# Pin both the toolchain patch and the multi-platform image digest. A mutable
# major-version tag can otherwise change the compiler and build environment
# underneath an unchanged commit.
FROM golang:1.27.4-alpine3.23@sha256:f70850ef6ce341e8b6427f677049145d63c0b7ce002d4d7e3d464828b1b96dcd AS build
WORKDIR /src

# Dependencies first, so a source-only change reuses the cached layer.
COPY go.mod go.sum* ./
RUN go mod download

COPY . .

# Stamped so a running relay can say what it is. Without this /health reports
# "dev" forever, and "which commit is actually deployed?" has no answer.
# Pass --build-arg VERSION=... for a plain docker build, or set VERSION at
# run time; see deployedVersion in cmd/relay.
ARG VERSION=dev

# Static, stripped, and reproducible. CGO is off so the result runs on scratch.
RUN CGO_ENABLED=0 go build -trimpath \
    -ldflags="-s -w -X main.version=${VERSION}" \
    -o /out/relay ./cmd/relay

FROM scratch
# The relay is an inbound-only static binary with optional outbound HTTPS
# telemetry (OTLP metrics / Pier analytics events). A scratch runtime with CA
# certificates removes the shell and package manager from the attack surface.
USER 10001:10001

COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /out/relay /relay

# Pier and other hosts may supply PORT; this is the fallback for a plain docker run.
ENV PORT=8080
EXPOSE 8080

ENTRYPOINT ["/relay"]
