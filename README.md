# libkrun-debian

Debian-format packaging repository for libkrun, libkrunfw, and crun on
Debian 13 (trixie). The `ubuntu-26.04` branch carries the Ubuntu 26.04
(resolute) packaging.

| Package | Version | Directory | Notes |
| --- | --- | --- | --- |
| libkrun | 1.19.8-1 | `libkrun/` | Requires cargo/rustc 1.99.1 from trixie-backports |
| libkrunfw | 5.6.5+ds-1 | `libkrunfw/` | Fetches the kernel from `libkrun/linux` tag `v5.6.5-6.12.115` at build time |
| crun | 1.32-1~bpo13+1+libkrun1 | `crun/` | Built with `--with-libkrun`; depends on libkrun1 and libkrunfw5 |

Each directory is a separate Debian source package with its own `debian/`
directory. Build them in dependency order with `./build.sh` or individually
with `dpkg-buildpackage -us -uc -b`.

Enable trixie-backports and install the newer Rust toolchain before building
libkrun:

```sh
echo 'deb http://deb.debian.org/debian trixie-backports main' \
    > /etc/apt/sources.list.d/trixie-backports.list
apt-get update
apt-get -t trixie-backports install cargo rustc libstd-rust-dev
```

Install `libkrun-dev` from the built libkrun package before building crun,
since crun checks for `libkrun.h` at configure time.
