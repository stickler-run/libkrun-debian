#!/bin/sh
set -eu

for package in libkrunfw libkrun crun; do
    echo "==> Building $package"
    (cd "$package" && dpkg-checkbuilddeps && dpkg-buildpackage -us -uc -b)
done
