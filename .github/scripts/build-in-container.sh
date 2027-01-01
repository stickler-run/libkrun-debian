#!/bin/bash
set -euo pipefail

DISTRO="${1:?usage: build-in-container.sh <debian-trixie|ubuntu-26.04> [all|libkrunfw|libkrun|crun]}"
PACKAGES="${2:-all}"
APT_REPO_URL="${APT_REPO_URL:-https://repo.stickler.run}"
export DEBIAN_FRONTEND=noninteractive

case "$DISTRO" in
  debian-trixie) SUITE="trixie" ;;
  ubuntu-26.04) SUITE="resolute" ;;
  *) echo "unsupported distro: $DISTRO" >&2; exit 1 ;;
esac

case "$PACKAGES" in
  all|libkrunfw|libkrun|crun) ;;
  *) echo "unsupported packages selection: $PACKAGES (expected all, libkrunfw, libkrun, or crun)" >&2; exit 1 ;;
esac

echo "==> Preparing $DISTRO build environment (packages=$PACKAGES)"
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  build-essential ca-certificates curl debhelper devscripts dpkg-dev git

configure_stickler_apt_repo() {
  echo "==> Configuring $APT_REPO_URL ($SUITE) for prebuilt dependencies"
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL "${APT_REPO_URL%/}/stickler-archive-keyring.pgp" \
    -o /etc/apt/keyrings/stickler-archive-keyring.pgp
  chmod 0644 /etc/apt/keyrings/stickler-archive-keyring.pgp
  cat > /etc/apt/sources.list.d/stickler.sources <<EOF
Types: deb
URIs: ${APT_REPO_URL%/}/
Suites: ${SUITE}
Components: main
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/stickler-archive-keyring.pgp
EOF
  apt-get update -qq
}

build_pkg() {
  local pkg="$1"
  echo "==> Building $pkg"
  (
    cd "/src/$pkg"
    dpkg-checkbuilddeps
    dpkg-buildpackage -us -uc -b -j"$(nproc)"
  )
}

rm -rf /src/dist
rm -f /src/*.deb /src/*.ddeb /src/*.changes /src/*.buildinfo

if [ "$PACKAGES" = "all" ] || [ "$PACKAGES" = "libkrunfw" ]; then
  echo "==> Installing libkrunfw build dependencies"
  apt-get install -y -qq --no-install-recommends \
    flex bison bc cpio libelf-dev python3-pyelftools
  build_pkg libkrunfw
fi

if [ "$PACKAGES" = "all" ] || [ "$PACKAGES" = "libkrun" ]; then
  echo "==> Installing Rust toolchain and libkrun build dependencies"
  if [ "$DISTRO" = "debian-trixie" ]; then
    echo 'deb http://deb.debian.org/debian trixie-backports main' \
      > /etc/apt/sources.list.d/trixie-backports.list
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends -t trixie-backports \
      cargo rustc libstd-rust-dev
  else
    apt-get install -y -qq --no-install-recommends \
      cargo rustc libstd-rust-dev
  fi
  apt-get install -y -qq --no-install-recommends \
    python3 pkgconf patchelf libdrm-dev libepoxy-dev libvirglrenderer-dev \
    libclang-dev
  build_pkg libkrun
fi

if [ "$PACKAGES" = "all" ] || [ "$PACKAGES" = "crun" ]; then
  if [ "$PACKAGES" = "all" ]; then
    echo "==> Installing locally built libkrun and libkrunfw packages for crun"
    dpkg -i /src/libkrun1_*.deb /src/libkrun-dev_*.deb /src/libkrunfw5_*.deb
    apt-get -f install -y -qq --no-install-recommends
  else
    configure_stickler_apt_repo
    echo "==> Installing libkrun1, libkrun-dev, and libkrunfw5 from $APT_REPO_URL ($SUITE)"
    apt-get install -y -qq --no-install-recommends libkrun1 libkrun-dev libkrunfw5
  fi

  echo "==> Installing crun build dependencies"
  crun_deps=(
    automake go-md2man gperf libcap-dev libcriu-dev libjson-c-dev
    libseccomp-dev libsystemd-dev libwasmedge-dev pkgconf python3
  )
  if [ "$DISTRO" = "ubuntu-26.04" ]; then
    crun_deps+=(libblake3-dev)
  fi
  apt-get install -y -qq --no-install-recommends "${crun_deps[@]}"

  build_pkg crun

  echo "==> Installing built crun and running smoke tests"
  dpkg -i /src/crun_*.deb
  crun --version > /tmp/crun-version
  cat /tmp/crun-version
  grep -q '+LIBKRUN' /tmp/crun-version
  [ "$(readlink -f /usr/bin/krun)" = "/usr/bin/crun" ]
  krun --version > /tmp/krun-version
  head -1 /tmp/krun-version
  ldd -r /usr/bin/crun >/dev/null
  dpkg-deb -I /src/crun_*.deb | grep -E '^ ?(Package|Version|Depends):'
elif [ "$PACKAGES" = "libkrun" ]; then
  echo "==> Installing built libkrun1 and verifying shared library linkage"
  dpkg -i /src/libkrun1_*.deb
  apt-get -f install -y -qq --no-install-recommends
  ldd -r /usr/lib/*/libkrun.so.1 >/dev/null
elif [ "$PACKAGES" = "libkrunfw" ]; then
  echo "==> Installing built libkrunfw5 and verifying shared library linkage"
  dpkg -i /src/libkrunfw5_*.deb
  apt-get -f install -y -qq --no-install-recommends
  ldd -r /usr/lib/*/libkrunfw.so.5 >/dev/null
fi

echo "==> Collecting artifacts"
mkdir -p /src/dist
shopt -s nullglob
for f in /src/*.deb /src/*.changes /src/*.buildinfo; do
  cp "$f" /src/dist/
done
chmod -R a+rX /src/dist
ls -lh /src/dist
