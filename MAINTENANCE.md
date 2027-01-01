# libkrun-debian maintenance guide

`libkrun-debian` packages libkrun, libkrunfw, and crun in Debian source-package
format. Each top-level package directory contains an upstream source tree and
its own `debian/` directory. The top-level `versions.txt` is the quick version
manifest, and `build.sh` builds the packages in dependency order.

## Branches

| Branch | Target | Packaging differences |
| --- | --- | --- |
| `main` | Debian 13 (trixie) | libkrun uses Rust 1.99.1 from trixie-backports; crun uses its embedded blake3 copy. |
| `ubuntu-26.04` | Ubuntu 26.04 LTS (resolute) | libkrun uses Rust 1.93.1 from the resolute archive; crun uses the system libblake3-dev. |

Branch rules:

- Make all upstream and packaging changes on `main` first, then merge
  `main` into `ubuntu-26.04` and resolve the packaging and docs conflicts in
  favor of the Ubuntu-specific files while carrying over upstream source
  changes.
- Keep branch-specific differences in `debian/` and the version/docs files.
  Upstream source trees should otherwise match between branches.
- `ubuntu-26.04` is published. Do not rewrite its history; merge `main` into
  it when bringing over changes.
- Update `versions.txt` and the package table in `README.md` whenever a
  version changes.

## Package layout

### libkrun (`libkrun/`)

- Produces `libkrun1` (SONAME `libkrun.so.1`) and `libkrun-dev`.
- `debian/rules` builds with `GPU=1 BLK=1 NET=1`, installs into the
  multiarch library directory, and skips upstream tests because they need KVM
  and network access.
- `debian/patches/` adapts the upstream Makefile to use `$CARGO` and the Rust
  target path.
- Rust toolchain: `main` requires cargo/rustc/libstd-rust-dev >= 1.99.1
  (trixie-backports); `ubuntu-26.04` requires >= 1.93.1 (resolute archive).
- ABI: libkrun 1.x is ABI 1 (`libkrun1`). libkrun 2.0.0 bumps the SONAME to
  `libkrun.so.2`, adds `libkrun_init.so.0`, replaces the old `krun_*` C API
  with a generated C API, and requires libkrunfw ABI 6. Do not move to
  libkrun 2.x until crun supports the new API; binary package names and crun's
  dependencies will need to change at the same time.

### libkrunfw (`libkrunfw/`)

- Produces `libkrunfw5` and `libkrunfw-dev`.
- The kernel is cloned during the build from
  `https://github.com/libkrun/linux.git` at tag
  `v<FULL_VERSION>-<KERNEL_VERSION>` (currently `v5.6.5-6.12.115`). Builds need
  network access plus `flex`, `bison`, `bc`, `cpio`, `libelf-dev`, and
  `python3-pyelftools`.
- `LIBDIR_Linux` selects `lib/<hostarch>-linux-gnu` when `/etc/debian_version`
  exists, which gives the Debian/Ubuntu multiarch path.
- ABI: libkrunfw 5.x is ABI 5 and pairs with libkrun 1.x. libkrunfw 6.1.1 is
  ABI 6 (Linux 7.3.8) and pairs with libkrun 2.x. When the ABI changes, rename
  the binary packages (`libkrunfw6`, `libkrunfw6-dev`) and update libkrun and
  crun dependencies together.
- The `shared-library-lacks-prerequisites` lintian override is intentional:
  the library bundles a kernel rather than linking a normal runtime.

### crun (`crun/`)

- Upstream crun plus Debian packaging imported from Debian. Produces `crun`,
  with `/usr/bin/krun -> crun` and `krun.1` when built with libkrun, and
  `crun-wasm` on amd64/arm64.
- `debian/rules` passes `DEB_CONFIGOPTS` through `override_dh_auto_configure`,
  regenerates `signals.c`, `mount_flags.c`, the man pages, and `tests/init`
  before building, and ignores upstream test failures during the build. The
  full suite needs a privileged, isolated machine. The
  `fix-testing-under-tmp.patch` patch adapts tests to run under `/tmp`.
- krun support: Build-Depends on `libkrun-dev (>= <libkrun version>)`; runtime
  Depends on `libkrun1 (>= <libkrun version>)` and
  `libkrunfw5 (>= <libkrunfw version>)`. crun loads libkrun with
  `dlopen("libkrun.so.1")`, so `dh_shlibdeps` cannot discover these
  dependencies; keep them explicit.
- blake3: `main` uses `--enable-embedded-blake3` and has no `libblake3-dev`
  Build-Depend because trixie does not provide it. `ubuntu-26.04` drops that
  flag, Build-Depends on `libblake3-dev`, and checks `debian/crun.substvars`
  for `blake3` as well as `json-c` so it fails if the embedded copy is used by
  mistake.
- Compatibility: crun 1.32 works with libkrun 1.19.8 and libkrunfw 5.6.5.
  crun 1.32 still uses the old libkrun 1.x C API; watch crun upstream for
  libkrun 2 support before upgrading libkrun to 2.0.0.

## Versioning conventions

On `main` (Debian):

- libkrun and libkrunfw use Debian versions directly (`1.19.8-1`,
  `5.6.5+ds-1`).
- trixie backports append `~bpo13+1`; the krun-enabled crun variant also
  appends `+libkrun1` (for example `1.32-1~bpo13+1+libkrun1`).
- Changelog distributions are `trixie` for libkrun/libkrunfw and
  `trixie-backports` for crun.

On `ubuntu-26.04`:

- Append `ubuntu1` to the Debian version (`1.19.8-1ubuntu1`,
  `5.6.5+ds-1ubuntu1`, `1.32-1ubuntu1+libkrun1`).
- The changelog distribution is `resolute`.
- Keep older changelog entries below the new top entry.

## Updating an upstream package

1. Check the release and its compatibility implications:
   - libkrun: <https://github.com/libkrun/libkrun/releases>; check `Makefile`
     for `ABI_VERSION`/`FULL_VERSION` and check the C header/API.
   - libkrunfw: <https://github.com/libkrun/libkrunfw/releases>; check
     `Makefile` for `ABI_VERSION`, `FULL_VERSION`, and `KERNEL_VERSION`.
   - crun: <https://github.com/containers/crun/releases> and the Debian pool
     at <https://deb.debian.org/debian/pool/main/c/crun/>. Prefer a Debian
     source package when one exists so Debian packaging changes come along
     with the source.
2. Obtain and verify the source:
   - For a crun upstream tarball, download `crun-<version>.tar.gz`,
     `crun-<version>.tar.gz.asc`, and `CHECKSUMS`. Verify the signature with
     the keyring in `crun/debian/upstream/signing-key.asc` (dearmor it for
     `gpgv`) and compare the tarball SHA256 with `CHECKSUMS`.
   - For a Debian source package, fetch `.dsc`, `.orig.tar.*`, and
     `.debian.tar.*`, verify checksums from the `.dsc`, and unpack the Debian
     packaging next to the upstream source.
   - Do not commit `.git` gitfile entries that upstream release tarballs can
     contain under `libocispec/*/.git`.
3. Replace the source tree on `main` while preserving `debian/`:
   - Remove the old source files except `debian/`, copy the new tree in, and
     delete stray `.git` files.
   - Check existing patches still apply, for example
     `cd crun && patch --dry-run -p1 < debian/patches/fix-testing-under-tmp.patch`.
     Rebase a patch if it no longer applies.
   - Update the top `debian/changelog` entry, `versions.txt`, and `README.md`.
4. Build and smoke-test on `main` in a trixie chroot.
5. Merge `main` into `ubuntu-26.04`, resolve conflicts by keeping the
   Ubuntu-specific `debian/`, `README.md`, and `versions.txt`, and build in a
   resolute chroot.
6. Push `main` first, then merge and push `ubuntu-26.04`. Push only when
   requested.

## Local build and verification

### Container build (matches CI)

Run `.github/scripts/build-in-container.sh <distro> [packages]` inside a
`debian:trixie` or `ubuntu:26.04` container:

```sh
docker run --rm -v "$PWD:/src" -w /src debian:trixie \
  bash /src/.github/scripts/build-in-container.sh debian-trixie all
```

Supported `packages` values: `all` (default), `libkrunfw`, `libkrun`, or
`crun`. When building `crun` alone, the script configures
`https://repo.stickler.run` for the target suite (`trixie` or `resolute`,
component `main`) and installs `libkrun1`, `libkrun-dev`, and `libkrunfw5`
instead of recompiling the kernel and Rust stack.

### Manual chroot build

Create a chroot with `mmdebstrap` for the target release, bind-mount
`/proc`, `/sys`, `/dev`, and `/dev/pts` into it, and install each package's
Build-Depends from its `debian/control`. On Ubuntu 26.04, `/proc` must be
mounted before running apt or crun: the Ubuntu Rust-based coreutils and
crun's `--version` re-exec path both need it.

Install the build dependencies in dependency order:

1. Build `libkrunfw`.
2. Build `libkrun`, then install the resulting `libkrun1` and `libkrun-dev`
   packages (plus `libkrunfw5` for the runtime dependency).
3. Build `crun`, whose configure step needs `libkrun.h` from `libkrun-dev`.

Use `dpkg-checkbuilddeps` before each build, then
`dpkg-buildpackage -us -uc -b`. `build.sh` runs the three packages in order,
but does not install `libkrun-dev` between the libkrun and crun builds, so
install the libkrun packages before invoking it on a clean machine.

### Smoke & workflow checks

After installing the packages:

```sh
crun --version                 # must include +LIBKRUN (and +WASM:wasmedge on amd64/arm64)
readlink -f /usr/bin/krun      # must resolve to /usr/bin/crun
ldd -r /usr/bin/crun           # verify shared library linkage
dpkg-deb -I crun_*.deb         # check libkrun1 and libkrunfw5 in Depends
```

Local script and workflow contract checks (also run by `ci-debian.yml` and
`ci-ubuntu.yml`):

```sh
shellcheck -S warning .github/scripts/build-in-container.sh
shellcheck -s sh build.sh
python3 -m unittest discover -s tests -v
```

The full upstream test suites are not runnable in an unprivileged chroot or
ordinary CI runner: crun's suite needs privileged container operations, and
libkrun's tests need KVM. crun's `dh_auto_test` runs the suite during the
build and ignores failures by design.

## CI and automated releases

- **CI (`ci-debian.yml` on `main`, `ci-ubuntu.yml` on `ubuntu-26.04`):** runs
  the fast `lint` job (`shellcheck` + `tests/test_workflows.py`) and calls
  `build-packages.yml` across `amd64` (`ubuntu-26.04`) and `arm64`
  (`ubuntu-26.04-arm`). Superseded pull-request runs are cancelled
  automatically. Both workflows also accept a `workflow_dispatch` `packages`
  input (`all`, `libkrunfw`, `libkrun`, or `crun`).
- **Release (`release.yml`):** triggers on `trixie-*` and `resolute-*` tags
  (and supports dry runs via `workflow_dispatch`):
  - **Full-stack tag** (e.g. `trixie-2027.01.01`, `resolute-2027.01.01`):
    builds `libkrunfw`, `libkrun`, and `crun` together (`packages=all`). Use
    a full-stack tag for the first release of a suite or whenever ABI/kernel
    versions change together.
  - **Single-package tag** (e.g. `trixie-crun-1.32-1`,
    `resolute-libkrun-1.19.8-1`, `trixie-libkrunfw-5.6.5-1`): builds only the
    named package (`crun` pulls `libkrun1`/`libkrun-dev`/`libkrunfw5` from
    `https://repo.stickler.run`).
  - **Prerelease channel:** tags ending in `-(rc|beta|alpha)[0-9.-]*` are
    marked `--prerelease` on GitHub and dispatched to the `prerelease` APT
    component instead of `main`.
  - **Tag format:** must be a URL-safe single path segment (no `/` or `~`;
    keep the real Debian version in `debian/changelog`).
  - **Publishing:** `release.yml` builds `amd64` + `arm64`, generates
    `SHA256SUMS`, attests build provenance, creates an idempotent GitHub
    Release, and dispatches `stickler-run/apt-repo` (`event_type: publish`)
    via the `apt-publish` environment (`APT_REPO_DISPATCH_TOKEN`). It queries
    the actual published GitHub Release asset filenames via `gh release view`
    so GitHub's `~`/`+` → `.` filename rewrites match.

## Release checklist

- [ ] Upstream source and signature verified.
- [ ] Existing patches apply to the new source.
- [ ] `debian/changelog`, `versions.txt`, and `README.md` updated on the
      branch.
- [ ] `ci-debian` (on `main`) and `ci-ubuntu` (on `ubuntu-26.04`) are green
      for both `amd64` and `arm64`.
- [ ] Tag and push `trixie-*` from `main`, wait for `stickler-run/apt-repo`
      `apt-deploy` to finish, then tag and push `resolute-*` from
      `ubuntu-26.04`.
- [ ] Verify `https://repo.stickler.run/manifest.txt` and `apt-get update`
      on target hosts.
