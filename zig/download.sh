#!/usr/bin/env sh
# Fetch the pinned Zig toolchain into ./zig/, verifying its checksum.
#
# Why a shell script when TIGER_STYLE says "write scripts in Zig": this is the
# bootstrap that obtains Zig, so it cannot itself be a Zig program (AGENTS.md,
# "Zig, Python or bash"). It stays minimal for that reason.
#
# The pin is a tarball URL plus SHA256, not a git tag: as of 2026-09-17 the Zig
# repository publishes no 0.16.0 tag (its tags stop at 0.15.2), so the release
# artifact is the only pinnable identity.
set -eu

ZIG_RELEASE="0.16.0"
ZIG_MIRROR="https://ziglang.org/download"

# sha256 of the official release tarballs, from ${ZIG_MIRROR}/index.json.
ZIG_CHECKSUMS=$(cat <<CHECKSUMS
x86_64-linux 70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00
CHECKSUMS
)

ZIG_ARCH="$(uname -m)"
ZIG_OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ZIG_TARGET="${ZIG_ARCH}-${ZIG_OS}"

ZIG_CHECKSUM="$(printf '%s\n' "$ZIG_CHECKSUMS" | awk -v t="$ZIG_TARGET" '$1 == t { print $2 }')"
if [ -z "$ZIG_CHECKSUM" ]; then
    printf 'zig/download.sh: unsupported target %s\n' "$ZIG_TARGET" >&2
    printf 'zig/download.sh: add its checksum from %s/index.json\n' "$ZIG_MIRROR" >&2
    exit 1
fi

ZIG_DIRECTORY="$(dirname "$0")"
ZIG_TARBALL="zig-${ZIG_TARGET}-${ZIG_RELEASE}.tar.xz"
ZIG_URL="${ZIG_MIRROR}/${ZIG_RELEASE}/${ZIG_TARBALL}"

if [ -x "${ZIG_DIRECTORY}/zig" ]; then
    ZIG_INSTALLED="$("${ZIG_DIRECTORY}/zig" version 2>/dev/null || echo none)"
    if [ "$ZIG_INSTALLED" = "$ZIG_RELEASE" ]; then
        printf 'zig %s already present\n' "$ZIG_RELEASE"
        exit 0
    fi
fi

printf 'downloading %s\n' "$ZIG_URL"
curl --fail --silent --show-error --location --output "/tmp/${ZIG_TARBALL}" "$ZIG_URL"

printf 'verifying sha256\n'
printf '%s  /tmp/%s\n' "$ZIG_CHECKSUM" "$ZIG_TARBALL" | sha256sum --check --status || {
    printf 'zig/download.sh: CHECKSUM MISMATCH for %s\n' "$ZIG_TARBALL" >&2
    printf 'zig/download.sh: expected %s\n' "$ZIG_CHECKSUM" >&2
    printf 'zig/download.sh: actual   %s\n' "$(sha256sum "/tmp/${ZIG_TARBALL}" | cut -d' ' -f1)" >&2
    rm -f "/tmp/${ZIG_TARBALL}"
    exit 1
}

printf 'extracting\n'
rm -rf "${ZIG_DIRECTORY}/lib" "${ZIG_DIRECTORY}/zig" "${ZIG_DIRECTORY}/doc"
tar -xf "/tmp/${ZIG_TARBALL}" -C "${ZIG_DIRECTORY}" --strip-components=1
rm -f "/tmp/${ZIG_TARBALL}"

"${ZIG_DIRECTORY}/zig" version
