#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
export ANDROID_NDK_ROOT="${ANDROID_NDK_ROOT:-${ANDROID_HOME:?Set ANDROID_HOME}/ndk/28.2.13676358}"
export PATH="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH"
version=3.5.10
archive="openssl-$version.tar.gz"
work="$root/build/openssl-source"
mkdir -p "$work"
cd "$work"
curl -fLsS --retry 4 "https://github.com/openssl/openssl/releases/download/openssl-$version/$archive" -o "$archive"
echo "809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03  $archive" | sha256sum -c -
tar xzf "$archive"
for abi in arm64-v8a armeabi-v7a x86_64; do
  case "$abi" in
    arm64-v8a) arch=arm64 ;;
    armeabi-v7a) arch=arm ;;
    x86_64) arch=x86_64 ;;
  esac
  prefix="$root/build/openssl/$abi"
  mkdir -p "$work/$abi"
  cd "$work/$abi"
  perl "../openssl-$version/Configure" "android-$arch" -D__ANDROID_API__=24 \
    no-shared no-tests no-apps no-module no-engine no-autoload-config \
    --prefix="$prefix" --libdir=lib -fPIC
  make -j"$(nproc)" build_libs
  make install_dev
done
