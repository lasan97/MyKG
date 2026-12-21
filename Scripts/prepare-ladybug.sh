#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor/ladybug"
arch="${1:-$(uname -m)}"
ladybug_version=0.22.3
openssl_version=3.5.9
openssl_checksum=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
macos_target=13.3

case "$arch" in
    arm64)
        ladybug_checksum=b60a13f4a5aeba0f10e68be8c524a2fd3920a8a683208fcee8507461537a92a3
        openssl_target=darwin64-arm64-cc
        upstream_openssl=/opt/homebrew/opt/openssl@3/lib
        ;;
    x86_64)
        ladybug_checksum=6747b37b9ee017e8cce6f1456dab8468602682c8fbda2153a97b5a9706dfb250
        openssl_target=darwin64-x86_64-cc
        upstream_openssl=/usr/local/opt/openssl@3/lib
        ;;
    *)
        printf 'Unsupported Mac architecture %s\n' "$arch" >&2
        exit 1
        ;;
esac

build_id="$arch $ladybug_version $openssl_version $macos_target"
if [[ -f "$vendor/.prepared" && "$(cat "$vendor/.prepared")" == "$build_id" &&
    -f "$vendor/include/lbug.h" && -f "$vendor/lib/liblbug.dylib" &&
    -f "$vendor/lib/libssl.3.dylib" && -f "$vendor/lib/libcrypto.3.dylib" ]]; then
    exit 0
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/mykg-ladybug.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$vendor/.cache" "$scratch/ladybug" "$scratch/lib"

verify_archive() {
    printf '%s  %s\n' "$2" "$1" | shasum -a 256 -c --status
}

download_archive() {
    local archive="$1" checksum="$2" url="$3"
    if [[ ! -f "$vendor/.cache/$archive" ]] ||
        ! verify_archive "$vendor/.cache/$archive" "$checksum"; then
        curl --proto '=https' --fail --location --silent --show-error --retry 2             --output "$scratch/$archive" "$url"
        verify_archive "$scratch/$archive" "$checksum"
        mv "$scratch/$archive" "$vendor/.cache/$archive"
    fi
}

ladybug_archive="liblbug-osx-$arch.tar.gz"
openssl_archive="openssl-$openssl_version.tar.gz"
download_archive "$ladybug_archive" "$ladybug_checksum"     "https://github.com/LadybugDB/ladybug/releases/download/v$ladybug_version/$ladybug_archive"
download_archive "$openssl_archive" "$openssl_checksum"     "https://github.com/openssl/openssl/releases/download/openssl-$openssl_version/$openssl_archive"
tar -xzf "$vendor/.cache/$ladybug_archive" -C "$scratch/ladybug"
tar -xzf "$vendor/.cache/$openssl_archive" -C "$scratch"

printf 'Building OpenSSL %s for %s\n' "$openssl_version" "$arch"
(
    cd "$scratch/openssl-$openssl_version"
    export MACOSX_DEPLOYMENT_TARGET="$macos_target"
    ./Configure "$openssl_target" "-mmacosx-version-min=$macos_target"         shared no-tests no-docs no-legacy no-module
    make -j "${MYKG_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}" build_libs
) > "$scratch/openssl-build.log" 2>&1 || {
    tail -100 "$scratch/openssl-build.log" >&2
    exit 1
}

cp "$scratch/ladybug/liblbug.$ladybug_version.dylib" "$scratch/lib/liblbug.0.dylib"
cp "$scratch/openssl-$openssl_version/libssl.3.dylib" "$scratch/lib/"
cp "$scratch/openssl-$openssl_version/libcrypto.3.dylib" "$scratch/lib/"

# Resolve dependencies in the app bundle and restore signatures after editing Mach-O load commands.
install_name_tool     -change "$upstream_openssl/libssl.3.dylib" '@loader_path/libssl.3.dylib'     -change "$upstream_openssl/libcrypto.3.dylib" '@loader_path/libcrypto.3.dylib'     "$scratch/lib/liblbug.0.dylib"
install_name_tool -id '@rpath/libssl.3.dylib'     -change /usr/local/lib/libcrypto.3.dylib '@loader_path/libcrypto.3.dylib'     "$scratch/lib/libssl.3.dylib"
install_name_tool -id '@rpath/libcrypto.3.dylib' "$scratch/lib/libcrypto.3.dylib"
for dylib in "$scratch/lib/"*.dylib; do
    codesign --force --sign - "$dylib"
done

mkdir -p "$vendor/include" "$vendor/lib"
rm -f "$vendor/.prepared"
install -m 644 "$scratch/ladybug/lbug.h" "$vendor/include/lbug.h"
install -m 755 "$scratch/lib/"*.dylib "$vendor/lib/"
ln -sfn liblbug.0.dylib "$vendor/lib/liblbug.dylib"
printf '%s\n' "$build_id" > "$vendor/.prepared"
