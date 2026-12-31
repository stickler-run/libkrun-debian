# GitHub Actions plan for Debian and Ubuntu package builds

This is a plan for building the krun-stack packages on GitHub Actions. It
covers Debian 13 (trixie) from `main` and Ubuntu 26.04 (resolute) from
`ubuntu-26.04`, with a reusable build workflow and an optional publishing
stage.

## Goals

- Build binary packages for both distributions on pull requests, branch
  pushes, manual runs, and releases.
- Run the same build and smoke-test steps for both distributions, keeping
  only the distro-specific setup in a small matrix or input.
- Upload `.deb`, `.changes`, and `.buildinfo` files as workflow artifacts.
- Leave room for a later signed APT repository or GitHub Release publishing
  job without mixing publishing credentials into the build job.

## Proposed workflow layout

```
.github/workflows/
  build-packages.yml    # reusable workflow (workflow_call)
  ci-debian.yml         # pull_request/push for main, workflow_dispatch
  ci-ubuntu.yml         # pull_request/push for ubuntu-26.04, workflow_dispatch
  release-packages.yml  # optional: tags/manual, calls build-packages.yml and publishes
```

`build-packages.yml` contains all build logic. `ci-debian.yml` and
`ci-ubuntu.yml` are thin callers that pass the distribution-specific inputs.
The reusable workflow and both callers should exist on both branches so each
branch can run its own CI and so a new branch only needs a new caller.

A single workflow with a branch-conditioned matrix would also work, but the
reusable workflow makes it easier to add future targets such as Ubuntu 26.10
or arm64 runners without duplicating the build steps.

## Branch and distribution mapping

| Branch | Distribution input | Container image | Differences |
| --- | --- | --- | --- |
| `main` | `debian-trixie` | `debian:trixie` | Add trixie-backports and install cargo/rustc/libstd-rust-dev 1.99.1. Build crun with embedded blake3; do not install libblake3-dev. |
| `ubuntu-26.04` | `ubuntu-26.04` | `ubuntu:26.04` (or `ubuntu:resolute`) | Use resolute's cargo/rustc/libstd-rust-dev 1.93.1. Install libblake3-dev and build crun with system blake3. |

Inputs to `build-packages.yml`:

- `distro`: `debian-trixie` or `ubuntu-26.04`
- `ref`: optional git ref; defaults to the caller's ref
- `upload_artifacts`: boolean, default `true`

The workflow maps `distro` to the container image, apt sources, and Rust
setup in one step so callers stay small.

## Triggers and permissions

`ci-debian.yml`:

- `pull_request` with `branches: [main]`
- `push` with `branches: [main]`
- `workflow_dispatch`

`ci-ubuntu.yml`:

- `pull_request` with `branches: [ubuntu-26.04]`
- `push` with `branches: [ubuntu-26.04]`
- `workflow_dispatch`

Workflow permissions should default to `contents: read`. Build jobs need no
secrets. Publishing credentials belong only in the optional release job.

Use a concurrency group per workflow and ref, with
`cancel-in-progress: ${{ github.event_name == 'pull_request' }}` so superseded
PR runs cancel but branch builds finish.

## Reusable build workflow

Run the build job on `ubuntu-latest` using a job container selected by the
distribution input, or explicitly via `docker run` if container jobs cause
tooling issues. The job needs network access for apt and for libkrunfw's
kernel clone. Set `timeout-minutes: 45`.

Steps:

1. **Checkout** the requested ref with `actions/checkout`.
2. **Prepare the build environment**:
   - Install `build-essential`, `devscripts`, `equivs`, `ca-certificates`, and
     `git`.
   - For Debian, add the `trixie-backports` apt source and install
     `cargo rustc libstd-rust-dev` from `trixie-backports`.
   - For Ubuntu, install `cargo rustc libstd-rust-dev` from the archive.
   - Install each package's remaining Build-Depends with
     `mk-build-deps -ir <package>/debian/control` in dependency order, or
     keep an explicit apt list in a script shared by both distros. Using the
     control files avoids drifting from packaging.
3. **Build libkrunfw**:
   `cd libkrunfw && dpkg-checkbuilddeps && dpkg-buildpackage -us -uc -b`.
4. **Build libkrun**:
   `cd libkrun && dpkg-checkbuilddeps && dpkg-buildpackage -us -uc -b`.
5. **Install the built libkrun packages** (`libkrun1_*.deb`,
   `libkrun-dev_*.deb`, `libkrunfw5_*.deb`) with `apt-get install -y` or
   `dpkg -i` followed by `apt-get -f install -y`, so the crun configure check
   finds `libkrun.h` and the runtime dependencies are satisfied.
6. **Build crun**:
   `cd crun && dpkg-checkbuilddeps && dpkg-buildpackage -us -uc -b`.
7. **Collect artifacts** into `dist/`: copy `*.deb`, `*.changes`, and
   `*.buildinfo` from the repository root (dpkg-buildpackage writes them to
   the parent of each package directory).
8. **Smoke-test the installed packages**:
   - `crun --version` must contain `+LIBKRUN` (and `+WASM:wasmedge` on
     amd64/arm64).
   - `/usr/bin/krun` must resolve to `/usr/bin/crun`.
   - `dpkg-deb -I dist/crun_*.deb` must list `libkrun1` and `libkrunfw5` in
     `Depends`.
   - Check that libkrunfw's kernel tag is the expected one and that the
     packages built with no missing dependencies.
9. **Upload artifacts** with `actions/upload-artifact`:
   name `krun-stack-${{ inputs.distro }}-${{ github.sha }}`, path `dist/*`,
   `if-no-files-found: error`, retention 14 to 30 days.

`build.sh` can be used as a reference, but CI should run the steps
explicitly because it must install libkrun-dev between the libkrun and crun
builds. Consider adding an optional install mode to `build.sh` later if both
local and CI builds should share one script.

## Caching and performance

- Start without caching. Measure a baseline first; libkrunfw's Linux kernel
  build dominates the run.
- Optionally cache the cargo registry (`~/.cargo/registry`) and
  `libkrun/target` keyed by `libkrun/Cargo.lock` plus the Rust version.
- Avoid caching the kernel source/build tree initially; it is large and
  changes with every libkrunfw version. If needed, cache
  `libkrunfw/linux-v*` separately keyed by the kernel tag.
- Use `apt-get` with a local archive cache only if apt downloads become
  noticeable.

## Architectures

Start with `amd64` on GitHub-hosted x86_64 runners. The packages declare
`amd64 arm64 riscv64` (libkrun/libkrunfw) and `any` (crun):

- `arm64`: add native arm64 GitHub runners when available; kernel builds
  under emulation are too slow.
- `riscv64`: QEMU emulation is only practical for small C packages, not for
  the libkrunfw kernel build; keep it out of the first workflow.

Add architecture as an explicit matrix input later rather than branching
inside the build steps.

## Optional publishing workflow

Keep publishing separate from PR and push builds. `release-packages.yml` can
be triggered by `workflow_dispatch` or by `v*` tags, call
`build-packages.yml` for each distribution, download the artifacts, and then
either:

1. **Simple first step:** attach the `.deb` files to a GitHub Release with
   `gh release upload`. This needs `contents: write` only in the release job.
2. **Signed APT repository later:** publish per-suite repositories
   (`dists/trixie/...` and `dists/resolute/...`) with separate `pool/`
   directories, generated using `reprepro` or `apt-ftparchive`. Sign the
   repository `Release` files with a GPG key stored in repository secrets
   and host the result on GitHub Pages or object storage. Do not mix Debian
   and Ubuntu suites in one distribution, and never expose signing secrets
   to pull-request jobs.

Start with workflow artifacts and a manual GitHub Release upload. Add a
signed APT repository only after the hosting and signing key ownership are
decided.

## Implementation order

1. Add `MAINTENANCE.md` and this plan to both branches.
2. Add `build-packages.yml`, `ci-debian.yml`, and `ci-ubuntu.yml`; run on
   `workflow_dispatch` first to validate the container images and build
   steps.
3. Enable pull-request and push triggers; add artifact upload and smoke
   checks.
4. Add caching and arm64 runners if build time or architecture coverage
   requires them.
5. Add `release-packages.yml` with the chosen publishing target.
