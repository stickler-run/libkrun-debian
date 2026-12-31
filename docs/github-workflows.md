# GitHub Actions plan for Debian and Ubuntu package builds

This plan covers building the libkrun-debian packages for Debian 13 (trixie)
from `main` and Ubuntu 26.04 (resolute) from `ubuntu-26.04`, rebuilding only
packages affected by a change, publishing `.deb` files as GitHub Release
assets, and serving one signed APT repository from GitHub Pages whose pool
paths redirect to releases across multiple repositories.

## Goals

- Rebuild only affected packages: a crun change must not rebuild libkrunfw,
  and a libkrunfw change must not rebuild libkrun or crun.
- Build binary packages for both distributions on pull requests, branch
  pushes, manual runs, and releases.
- Store `.deb` binaries in each source repository's GitHub Releases; GitHub
  Pages stores only APT metadata (keyring, indexes, signatures, manifest).
- Aggregate packages from this repository and other repositories (for
  example `benalbrecht/stickler`) into one APT repository with per-suite
  indexes.
- Keep signing keys and publishing credentials out of pull-request and
  ordinary build jobs.

## Repositories and workflow layout

This package monorepo:

```
.github/workflows/
  build-packages.yml    # reusable: inputs distro, package, ref
  ci-debian.yml         # PR/push main + workflow_dispatch
  ci-ubuntu.yml         # PR/push ubuntu-26.04 + workflow_dispatch
  release-package.yml   # workflow_dispatch/tag: build, GitHub Release, dispatch apt-repo
```

Separate `apt-repo` repository:

```
.github/workflows/
  apt-publish.yml       # repository_dispatch/workflow_dispatch: metadata, signing, Pages deploy
```

`apt-publish.yml` can follow the same split as the existing Stickler
pipeline: an `apt-build-sign` job in the `apt-publish` environment with the
signing key, followed by an `apt-deploy` job in the `github-pages`
environment with `pages: write` and `id-token: write` but no signing key.

Other package repositories (such as `benalbrecht/stickler`) need a release
workflow that creates a GitHub Release with their `.deb` assets and
dispatches `apt-repo`; they do not own or deploy the Pages site.

## Branch, distribution, and suite mapping

| Branch | Distro input | APT suite | Container image | Differences |
| --- | --- | --- | --- | --- |
| `main` | `debian-trixie` | `trixie` | `debian:trixie` | Add trixie-backports and install cargo/rustc/libstd-rust-dev 1.99.1. Build crun with embedded blake3; do not install libblake3-dev. |
| `ubuntu-26.04` | `ubuntu-26.04` | `resolute` | `ubuntu:26.04` (or `ubuntu:resolute`) | Use resolute's cargo/rustc/libstd-rust-dev 1.93.1. Install libblake3-dev and build crun with system blake3. |

Keep separate branches for the two distributions. Debian and Ubuntu need
different static `debian/control` and `debian/rules` settings (Rust version,
blake3 mode) and different changelog versions/distributions. Use `main` as
the source of truth for all changes and merge `main` into `ubuntu-26.04`
when updating it; resolve packaging/docs conflicts in favor of the
Ubuntu-specific files.

### Release tags

Git tags are repository-global, so a release tag must identify both the
distribution suite and the package version without colliding across
branches. Use URL-safe single path segments, for example:

- `trixie-crun-1.32-1`
- `resolute-crun-1.32-1`
- `trixie-libkrunfw-5.6.5+ds-1`

Avoid `/` and `~` in tags (replace `~` with `-` or `.` if needed). Keep the
real Debian version in package metadata and in the `.deb` asset filename.

## Change detection and rebuild rules

Use package-scoped path filters (separate workflow callers or a
`paths-filter` job) so each change builds only its dependency closure:

| Changed path | Packages to build |
| --- | --- |
| `libkrunfw/**` | libkrunfw only |
| `libkrun/**` | libkrun, then crun against the newly built headers |
| `crun/**` | crun only |
| docs (`README.md`, `MAINTENANCE.md`, `docs/**`) | none |

When crun is built without libkrun being rebuilt in the same run, install
`libkrun-dev`, `libkrun1`, and `libkrunfw5` from the APT repository (or
download the latest release artifacts) instead of rebuilding them. When
libkrun changes, build crun in the same workflow using the freshly built
libkrun packages. libkrunfw is not a build dependency of libkrun or crun, so
it is only rebuilt when its own directory changes.

## Reusable build workflow

`build-packages.yml` takes `distro`, `package`, and an optional `ref`, and
builds one package at a time:

1. Checkout the requested ref.
2. Prepare the distribution environment:
   - Install `build-essential`, `devscripts`, `equivs`, `ca-certificates`, and
     `git`.
   - For Debian, add `trixie-backports` and install `cargo rustc
     libstd-rust-dev` from it.
   - For Ubuntu, install `cargo rustc libstd-rust-dev` from the archive.
   - Install package Build-Depends from the package's `debian/control` using
     `mk-build-deps -ir`.
3. Build the requested package with `dpkg-checkbuilddeps` followed by
   `dpkg-buildpackage -us -uc -b`.
4. Collect `*.deb`, `*.changes`, and `*.buildinfo` from the repository root
   into `dist/`.
5. Run smoke tests when relevant:
   - `crun --version` contains `+LIBKRUN` and `+WASM:wasmedge` on amd64/arm64.
   - `/usr/bin/krun` resolves to `/usr/bin/crun`.
   - `dpkg-deb -I` shows the expected `libkrun1`/`libkrunfw5` dependencies.
   - libkrunfw's kernel tag matches the expected upstream tag.
6. Upload `dist/*` as a workflow artifact for PR/push builds, or attach it
   to a GitHub Release from the release workflow.

Set `timeout-minutes: 45`; libkrunfw's kernel clone and build dominates the
run, and libkrun's Rust LTO build is the next slowest step. Start without
caching; optionally cache the cargo registry and `libkrun/target` keyed by
`Cargo.lock` plus Rust version. Avoid caching the kernel tree initially.

Start with `amd64`. Add native arm64 runners later for `arm64`; keep
`riscv64` out of the first workflow because kernel builds under emulation are
impractical.

## Release-linked APT repository

This adapts the Stickler release design in `stickler-run/apt-repo`: GitHub
Pages serves only APT metadata at `https://repo.stickler.run`, while each
`.deb` stays attached to a GitHub Release in the source repository.

### Pages layout

```
<archive-keyring>.pgp
dists/<suite>/main/binary-amd64/Packages*
dists/<suite>/main/binary-amd64/Release
dists/<suite>/Release
dists/<suite>/InRelease
dists/<suite>/Release.gpg
manifest.txt
```

There is no `pool/` directory of binaries on Pages. Each `Packages` entry
uses a repository-namespaced `Filename`:

```
Filename: pool/<repo-id>/<tag>/<asset>.deb
```

For example:

```
pool/libkrun-debian/trixie-crun-1.32-1/crun_1.32-1~bpo13+1+libkrun1_amd64.deb
pool/stickler/v0.1.0/stickler_0.1.0_amd64.deb
```

`<repo-id>` is a short configured identifier (`libkrun-debian`, `stickler`, ...);
including it prevents collisions between repositories and tags.

### Redirecting pool URLs to releases

Use a Cloudflare Redirect Rule per source repository (recommended; simple
and keeps repository mappings independent):

- `https://repo.stickler.run/pool/libkrun-debian/*/*.deb` redirects to
  `https://github.com/stickler-run/libkrun-debian/releases/download/${1}/${2}.deb`
- `https://repo.stickler.run/pool/stickler/*/*.deb` redirects to
  `https://github.com/benalbrecht/stickler/releases/download/${1}/${2}.deb`

The first wildcard captures the release tag and the second captures the
asset filename without `.deb`. APT follows the HTTP 302 to the GitHub
Release asset. If there are many repositories or asset filenames with `+`
or `~` need explicit URL encoding, a single Cloudflare Worker on `/pool/*`
can perform the same mapping.

A custom domain proxied through Cloudflare is required for redirect rules
(as in the Stickler document); bare `github.io` Pages URLs cannot have
Cloudflare redirects. GitHub Release assets must be publicly downloadable
(public repositories), or a Worker/proxy would need to authenticate.

### Publishing flow

1. **Source repository release workflow** builds the changed package(s),
   creates a GitHub Release for the suite/package tag, attaches the `.deb`
   (and `.changes`/`.buildinfo`) assets, and dispatches `apt-repo` with
   `{repo_id, tag, suite, packages}`. This cross-repository dispatch needs a
   PAT or GitHub App token, or `apt-repo` can run a scheduled/manual scan of
   configured releases to avoid that credential.
2. **`apt-build-sign` in `apt-repo`** runs in the `apt-publish` environment
   with the signing key secret and `contents: read` only. It downloads the
   release assets into a temporary staging tree at
   `pool/<repo-id>/<tag>/`, generates `Packages` with `apt-ftparchive`
   (or `reprepro`) per suite/architecture, compresses the indexes, writes
   and signs `Release`/`InRelease`/`Release.gpg`, verifies the signatures
   with `sqv` or `gpgv`, computes `manifest.txt` SHA-256 digests, and
   uploads the signed metadata artifact. The staging binaries are discarded,
   never deployed to Pages.
3. **`apt-deploy` in `apt-repo`** runs in the `github-pages` environment
   with `pages: write` and `id-token: write` but no signing key. It checks
   out the Pages branch, verifies the live `manifest.txt` digest matches
   the `base_manifest_sha256` from `apt-build-sign` (compare-and-swap),
   overlays the metadata into the Pages site, uploads the Pages artifact,
   and deploys under the shared `pages` concurrency group. On a CAS
   mismatch (overlapping publishes), abort and re-run the publish job.
4. **`--rebuild` mode** scans all releases across every configured source
   repository and reconstructs the complete `trixie`/`resolute` metadata
   from the `.deb` assets. Binaries remain on GitHub Releases; only metadata
   is rebuilt.
5. **Idempotency**: if a package version is already present in a suite,
   skip it so repeated dispatches or `--rebuild` runs do not churn the
   index. Keep packages from other repositories in the same suite when
   merging.

### Multiple repositories

Yes, this is feasible with multiple repositories. The key additions over
the single-repository Stickler setup are:

- Namespace `Filename` with `<repo-id>/<tag>` so assets from different
  repositories and releases cannot collide.
- Keep one central `apt-repo` repository as the only writer to Pages,
  signing-key owner, and CAS coordinator; source repositories only publish
  GitHub Releases and trigger it.
- Map each `<repo-id>` to its GitHub repository in `apt-repo` configuration
  and add one Cloudflare redirect rule per repository (or a Worker mapping).
- Use public repositories (or a Worker with a token) so APT clients can
  download release assets; GitHub Release assets are not subject to Pages
  storage limits.
- Give each repository a release workflow that uploads its `.deb` assets to
  a GitHub Release and dispatches `apt-repo`; `benalbrecht/stickler` needs no
  other integration work. Stickler's `stable`/`testing` suites use the
  prerelease tag rule in `config/repos.json` (`v*` without `-` to `stable`,
  tags with `-` to `testing`).

## Implementation order

1. Add path-filtered `build-packages.yml`, `ci-debian.yml`, and
   `ci-ubuntu.yml` to both branches; validate with `workflow_dispatch` for
   each package and test that crun-only and libkrunfw-only changes rebuild
   only the expected packages.
2. Add `release-package.yml` to build a selected package, create the GitHub
   Release with `.deb` assets, and dispatch `apt-repo`.
3. Create the `apt-repo` repository with the metadata/signing/deploy
   workflow adapted from Stickler; configure the custom domain, Cloudflare
   redirect rules, environments, and signing key; test dry-run signing and
   `--rebuild`.
4. Add the release workflow and `repo-id` mapping for `benalbrecht/stickler`,
   then verify both repositories' packages appear in the APT repository.
5. Add caching and arm64 runners if build time or architecture coverage
   requires them.
