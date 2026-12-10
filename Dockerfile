# Shared Alternet Caddy base image.
#
# Downstream systems pull this and COPY their own static assets on top:
#
#   FROM ghcr.io/alternet-dev/caddy:<pinned-tag>
#   COPY static/admin/ /srv/admin/
#   COPY static/docs/  /srv/docs/
#
# The -builder stage runs xcaddy once with every plugin we rely on; the
# runtime stage pulls in the compiled binary over a vanilla caddy:alpine
# (which already ships ca-certificates for Let's Encrypt trust).

# Update both base-image digests when changing this version.
ARG CADDY_VERSION=2.11.4

# Plugin versions are pinned so two builds of the same image tag produce the
# same binary. Unpinned `--with` resolves to whatever is latest at build time,
# which makes a tag mean different things on different days.
#
# Each ARG name is what .github/workflows/check-upstream.yml derives from the
# upstream repo path (last segment, uppercased, dashes to underscores). Renaming
# one silently drops it from the upstream check.
ARG CADDY_RATELIMIT_VERSION=v0.1.0
ARG CADDY_SECURITY_VERSION=v1.1.64

FROM caddy:${CADDY_VERSION}-builder@sha256:369218c81ca6d6af249981221b3a5c764d886dd5b058f51d144066de13f2418d AS builder

# ARGs declared before the first FROM are not in scope inside a stage.
ARG CADDY_RATELIMIT_VERSION
ARG CADDY_SECURITY_VERSION

# Plugin inventory. Each addition bumps the "-alternet<N>" suffix.
# Future candidates (evaluate before adding): caddy-waf (Coraza OWASP CRS).
RUN xcaddy build \
    --with github.com/mholt/caddy-ratelimit@${CADDY_RATELIMIT_VERSION} \
    --with github.com/greenpau/caddy-security@${CADDY_SECURITY_VERSION}

FROM caddy:${CADDY_VERSION}-alpine@sha256:6aeddd44c3078b0f9a35206472a11420648a79c184603ef95957d0a20044cb2b
COPY --from=builder /usr/bin/caddy /usr/bin/caddy

# NO frontend or docs static assets are baked in here — those live in
# per-system images that FROM this base and COPY static/*/ on top.

LABEL org.opencontainers.image.source="https://github.com/alternet-dev/caddy-image"
LABEL org.opencontainers.image.description="Alternet shared xcaddy build (ratelimit + security plugins)."
LABEL org.opencontainers.image.licenses="Apache-2.0"
