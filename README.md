# alternet-dev/caddy-base

Shared Caddy base image for every Alternet-managed system.

`application-template` used to run `xcaddy build` at every per-system
init, producing a `ghcr.io/<org>/<system>-caddy:<sha>` image that
re-compiled an identical plugin set. Moving the build here once means
downstream Dockerfiles just pull this image and `COPY` their own static
assets on top.

## Consumer pattern

In the downstream system's `helm/caddy/Dockerfile`:

```dockerfile
FROM ghcr.io/alternet-dev/caddy:<pinned-tag>

# Admin frontend static assets (built by react/stage_admin_frontend.sh)
COPY static/admin/ /srv/admin/

# Internal docs portal static assets (built by make docs-site-stage)
COPY static/docs/ /srv/docs/
```

**Always pin a concrete tag. Never use `:latest` in production — it
moves without warning when we publish a new `-alternet` build.**

## Plugin inventory

| Plugin                                     | Why                                          |
| ------------------------------------------ | -------------------------------------------- |
| `github.com/mholt/caddy-ratelimit`         | Per-route `guest_views` / `authenticated_*` edge rate limits used in every system. |
| `github.com/greenpau/caddy-security`       | Authorization primitives for the edge matcher layer (hidden/masked paths, auth-host routing). |

Future candidates (not yet included): `caddy-waf` (Coraza OWASP CRS). Evaluate
operational overhead before adding; every addition bumps `-alternet<N>`.

## Tag scheme

`<upstream-caddy-version>-alternet<N>` where `N` increments when this
repo's plugin list or pinned plugin versions change. An upstream Caddy
bump resets `N` to `1` for the new upstream version.

Examples:

| Tag                 | Meaning                                              |
| ------------------- | ---------------------------------------------------- |
| `2.11.2-alternet1`  | Initial release with `caddy-ratelimit` + `caddy-security`. |
| `2.11.2-alternet2`  | Added `caddy-waf` (hypothetical — not yet published). |
| `2.12.0-alternet1`  | Upstream Caddy bumped to 2.12.0, same plugin set, `N` resets. |

`:latest` tracks the highest `<upstream>-alternet<max-N>`. Pin a real tag
in consumers; `:latest` is operator-facing only.

## Versioning contract

* For a Dockerfile with digest-pinned bases, the upstream Caddy version in the
  release tag must match `ARG CADDY_VERSION` in the tagged `Dockerfile`. The
  `-alternet<N>` suffix is not part of that version, so `v2.11.4-alternet1`
  needs `ARG CADDY_VERSION=2.11.4`.
* For older Dockerfiles with tag-only Caddy bases, CI uses the release tag's
  upstream version as the `CADDY_VERSION` build argument.
* The git tag drives CI. Pushing `v2.11.2-alternet1` triggers build +
  publish to `ghcr.io/alternet-dev/caddy:2.11.2-alternet1` and
  `ghcr.io/alternet-dev/caddy:latest`.
* A manual run of the updated workflow builds the requested tag after checking
  that its commit is on `trunk`.
* Push release tags for commits on `trunk`. A tag push runs the workflow from
  the tagged commit. The ancestry check covers tag pushes for commits that
  contain it. Older workflow versions run without the check. The check catches
  accidental tagging from the wrong commit. It is not an access control.
  Creating a tag requires repository write access. For GitHub Apps, Contents
  write can suffice to tag an existing commit. Pushing a workflow edit also
  requires Workflows write.
* Plugin adds/removes bump `N`.
* Changes to `CADDY_RATELIMIT_VERSION` or `CADDY_SECURITY_VERSION` bump `N`.

## Bump process

**Upstream Caddy bump** (`v2.11.2-alternet1` → `v2.12.0-alternet1`):

1. Update `ARG CADDY_VERSION` in `Dockerfile` and pin both `FROM` references
   to the new version's multi-platform image digests.
2. `docker build .` locally to confirm the plugin set still compiles.
3. Commit and push to `trunk`.
4. `git tag v2.12.0-alternet1 && git push --tags`.
5. Watch CI; confirm the new tag appears under
   [`ghcr.io/alternet-dev/caddy`](https://github.com/alternet-dev/caddy-base/pkgs/container/caddy).
6. Announce the new tag to downstream systems; they pin at their own cadence.

**Plugin change** (adding/removing/upgrading a plugin):

1. Update the plugin's version `ARG` for an upgrade. Edit the `xcaddy build`
   invocation when adding or removing a plugin.
2. Update the **Plugin inventory** table in this README.
3. Commit and push to `trunk`.
4. Tag `v<current-upstream>-alternet<N+1>` and push.

The `check-upstream.yml` workflow opens an issue when Caddy publishes
a new upstream release, so step 1 of the upstream-bump flow is prompted
automatically.

## CA trust

`caddy:<version>-alpine` (the runtime base here) ships `ca-certificates`
via Alpine's base. No additional certs are needed for Let's Encrypt
validation.

## License

This repo holds the build recipe. The published image contains upstream
Caddy (Apache-2.0) and the plugins listed above (each under its own
upstream license). See each project's `LICENSE` for terms.

## Contributing

Changes should come from `alternet-dev` maintainers. External plugin
proposals: open an issue describing the plugin, the operational need,
and any runtime overhead.
