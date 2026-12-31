#!/bin/bash
set -euo pipefail

DISTRO="${1:?usage: build-in-container.sh <debian-trixie|ubuntu-26.04>}"
export DEBIAN_FRONTEND=noninteractive

case "$DISTRO" in
  debian-trixie|ubuntu-26.04) ;;
  *) echo "unsupported distro: $DISTRO" >&2; exit 1 ;;
esac

echo "==> Preparing $DISTRO build environment"
apt-get update
apt-get install -y --no-install-recommends \
  build-essential ca-certificates curl debhelper devscripts dpkg-dev git

if [ "$DISTRO" = "debian-trixie" ]; then
  echo 'deb http://deb.debian.org/debian trixie-backports main' \
    > /etc/apt/sources.list.d/trixie-backports.list
  apt-get update
  apt-get install -y --no-install-recommends -t trixie-backports \
    cargo rustc libstd-rust-dev
else
  apt-get install -y --no-install-recommends \
    cargo rustc libstd-rust-dev
fi

build_pkg() {
  local pkg="$1"
  echo "==> Building $pkg"
  (
    cd "/src/$pkg"
    dpkg-checkbuilddeps
    dpkg-buildpackage -us -uc -b -j"$(nproc)"
  )
}

echo "==> Installing libkrunfw build dependencies"
apt-get install -y --no-install-recommends \
  flex bison bc cpio libelf-dev python3-pyelftools

echo "==> Installing libkrun build dependencies"
apt-get install -y --no-install-recommends \
  python3 pkgconf patchelf libdrm-dev libepoxy-dev libvirglrenderer-dev \
  libclang-dev

build_pkg libkrunfw
build_pkg libkrun

echo "==> Installing built libkrun packages for crun"
dpkg -i /src/libkrun1_*.deb /src/libkrun-dev_*.deb /src/libkrunfw5_*.deb
apt-get -f install -y --no-install-recommends

echo "==> Installing crun build dependencies"
crun_deps="automake go-md2man gperf libcap-dev libcriu-dev libjson-c-dev \
  libseccomp-dev libsystemd-dev libwasmedge-dev pkgconf python3"
if [ "$DISTRO" = "ubuntu-26.04" ]; then
  crun_deps="$crun_deps libblake3-dev"
fi
# shellcheck disable=SC2086
apt-get install -y --no-install-recommends $crun_deps

build_pkg crun

echo "==> Installing built crun and running smoke tests"
dpkg -i /src/crun_*.deb
crun --version > /tmp/crun-version
cat /tmp/crun-version
grep -q '+LIBKRUN' /tmp/crun-version
[ "$(readlink -f /usr/bin/krun)" = "/usr/bin/crun" ]
krun --version > /tmp/krun-version
head -1 /tmp/krun-version
dpkg-deb -I /src/crun_*.deb | grep -E '^ ?(Package|Version|Depends):'

echo "==> Collecting artifacts"
mkdir -p /src/dist
shopt -s nullglob
for f in /src/*.deb /src/*.changes /src/*.buildinfo; do
  cp "$f" /src/dist/
done
chmod -R a+rX /src/dist
ls -lh /src/dist
