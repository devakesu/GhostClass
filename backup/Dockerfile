# ==============================================================================
# GhostClass - Database Backup Container (Post-Quantum & Classical Support)
#
# Minimal, hardened Alpine-based container for executing automated PostgreSQL
# backups, zstd compression, age encryption (with age-plugin-simplepq support),
# and Cloudflare R2 uploads.
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. Builder Stage: Compile age-plugin-simplepq (Post-Quantum Hybrid ML-KEM/Kyber)
# ------------------------------------------------------------------------------
FROM rust:1.100.1-alpine3.24@sha256:18f976945a72e7862f00f6aa3b3c96e4abb0db4316dbb098498b0eb1b936c915 AS pq-builder

RUN apk add --no-cache musl-dev && \
    cargo install --root /install age-plugin-simplepq

# ------------------------------------------------------------------------------
# 2. Builder Stage: Compile age with patched Go stdlib & x/crypto
# ------------------------------------------------------------------------------
FROM golang:1.27.4-alpine3.24@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS age-builder

WORKDIR /src
RUN wget -O /tmp/age.tar.gz "https://github.com/FiloSottile/age/archive/refs/tags/v1.4.0.tar.gz" && \
    echo "9f0d15f26b5cc6c8f5770ba7442c3d42196eb8a10f9ac136c8dae06408a74a72  /tmp/age.tar.gz" | sha256sum -c - && \
    tar -xz --strip-components=1 -f /tmp/age.tar.gz && \
    rm -f /tmp/age.tar.gz && \
    go get golang.org/x/crypto@v0.58.0 && \
    go mod tidy && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -X main.Version=v1.4.0" -o /out/age ./cmd/age && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w -X main.Version=v1.4.0" -o /out/age-keygen ./cmd/age-keygen

# ------------------------------------------------------------------------------
# 3. Runtime Stage
# ------------------------------------------------------------------------------
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

ARG APP_COMMIT_SHA=HEAD
ENV APP_COMMIT_SHA=${APP_COMMIT_SHA}
ARG IMAGE_DIGEST
ENV IMAGE_DIGEST=${IMAGE_DIGEST}

# Install required tools
RUN apk add --no-cache \
    bash \
    curl \
    wget \
    tar \
    jq \
    ca-certificates \
    postgresql17-client \
    zstd \
    aws-cli \
    && rm -rf /var/cache/apk/*

# Copy compiled Post-Quantum plugin & age binaries to PATH
COPY --from=pq-builder /install/bin/age-plugin-simplepq /usr/local/bin/age-plugin-simplepq
COPY --from=age-builder /out/age /usr/local/bin/age
COPY --from=age-builder /out/age-keygen /usr/local/bin/age-keygen

# Install Infisical CLI & Supercronic cron daemon (SHA-256 verified, multi-arch)
RUN set -eu; \
    ARCH=$(uname -m); \
    case "${ARCH}" in \
      x86_64) \
        BIN_ARCH="amd64"; \
        INF_SHA="e0838b649e3cbf61a991e6eac4d9877ecadcbdbf233e4b5e988a1e9063482848"; \
        SUP_SHA="e618162b8c48b42027460defcfebf68349011c99c65e263a9965623a035be48f" ;; \
      aarch64|arm64) \
        BIN_ARCH="arm64"; \
        INF_SHA="cd0f3f84d6275edb05418156856fc3f2a1bf68e8a13ae15c5fd3a7e39a82a35f"; \
        SUP_SHA="24b5a952bd025cb4d49f900b9c68e3d7c525e155296b08457cb9bc6514be2a1d" ;; \
      *) echo "Unsupported arch: ${ARCH}"; exit 1 ;; \
    esac; \
    wget -O /tmp/infisical.tar.gz "https://github.com/Infisical/cli/releases/download/v0.45.19/cli_0.45.19_linux_${BIN_ARCH}.tar.gz" && \
    echo "${INF_SHA}  /tmp/infisical.tar.gz" | sha256sum -c - && \
    tar -xz -C /usr/local/bin -f /tmp/infisical.tar.gz infisical && \
    rm -f /tmp/infisical.tar.gz && \
    wget -O /usr/local/bin/supercronic "https://github.com/aptible/supercronic/releases/download/v0.2.52/supercronic-linux-${BIN_ARCH}" && \
    echo "${SUP_SHA}  /usr/local/bin/supercronic" | sha256sum -c - && \
    chmod +x /usr/local/bin/infisical /usr/local/bin/supercronic /usr/local/bin/age-plugin-simplepq /usr/local/bin/age /usr/local/bin/age-keygen

# Create non-root backup user
RUN addgroup -g 10001 backupgroup && \
    adduser -u 10001 -G backupgroup -s /bin/bash -D backupuser && \
    mkdir -p /home/backupuser /tmp && \
    chown -R backupuser:backupgroup /home/backupuser /tmp

# Copy backup and restore scripts
COPY backup/backup-db.sh /usr/local/bin/backup-db.sh
COPY backup/restore-db.sh /usr/local/bin/restore-db.sh
COPY backup/entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/backup-db.sh \
             /usr/local/bin/restore-db.sh \
             /usr/local/bin/entrypoint.sh

USER backupuser
WORKDIR /home/backupuser

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
