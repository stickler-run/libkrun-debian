# libkrun-debian

Debian-format packaging repository for libkrun, libkrunfw, and crun on
Ubuntu 26.04 (resolute). The `main` branch carries the Debian 13 (trixie)
packaging.

| Package | Version | Directory | Notes |
| --- | --- | --- | --- |
| libkrun | 1.19.8-1ubuntu1 | `libkrun/` | Builds with cargo/rustc 1.93.1 from resolute |
| libkrunfw | 5.6.5+ds-1ubuntu1 | `libkrunfw/` | Fetches the kernel from `libkrun/linux` tag `v5.6.5-6.12.115` at build time |
| crun | 1.32-1ubuntu1+libkrun1 | `crun/` | Built with `--with-libkrun` and the system libblake3; depends on libkrun1 and libkrunfw5 |

Each directory is a separate Debian source package with its own `debian/`
directory. Build them in dependency order with `./build.sh` or individually
with `dpkg-buildpackage -us -uc -b`.

Ubuntu 26.04 provides the required Rust toolchain (cargo/rustc 1.93.1) and
libblake3-dev in its archive, so no backports are needed. Install each
package's build dependencies from its `debian/control` before building
(for example with `apt-get build-dep` after enabling `deb-src` entries, or
`mk-build-deps -ir <package>/debian/control` from `devscripts` and `equivs`).

Install `libkrun-dev` from the built libkrun package before building crun,
since crun checks for `libkrun.h` at configure time.
