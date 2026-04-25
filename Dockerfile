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

ARG CADDY_VERSION=2.11.2

FROM caddy:${CADDY_VERSION}-builder AS builder

# Plugin inventory. Each addition bumps the "-alternet<N>" suffix.
# Future candidates (evaluate before adding): caddy-waf (Coraza OWASP CRS).
RUN xcaddy build \
    --with github.com/mholt/caddy-ratelimit \
    --with github.com/greenpau/caddy-security

FROM caddy:${CADDY_VERSION}-alpine
COPY --from=builder /usr/bin/caddy /usr/bin/caddy

# NO frontend or docs static assets are baked in here — those live in
# per-system images that FROM this base and COPY static/*/ on top.

LABEL org.opencontainers.image.source="https://github.com/alternet-dev/caddy-base"
LABEL org.opencontainers.image.description="Alternet shared xcaddy build (ratelimit + security plugins)."
LABEL org.opencontainers.image.licenses="Apache-2.0"
