#!/bin/sh
#
# Installs a prebuilt indeks binary. Meant to be run straight from a pipe:
#
#   curl -fsSL https://raw.githubusercontent.com/ain/indeks/main/install.sh | sh
#
# Environment:
#   INDEKS_VERSION      tag to install, e.g. v0.1.0. Default: the latest release.
#   INDEKS_INSTALL_DIR  where to put the binary. Default: $HOME/.local/bin.
#
# POSIX sh on purpose: this has to run under dash and under macOS's ancient
# bash without anyone thinking about which. Windows is not covered — the
# release carries a .zip for it, and there is no shell here worth assuming.

set -eu

REPO="ain/indeks"
BIN="indeks"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

need() {
    command -v "$1" >/dev/null 2>&1 || die "$1 is required but not installed"
}

# uname's names for a platform are not the target triple's names, and the
# mapping is the only part of this script that has to stay in step with the
# release workflow's matrix.
detect_target() {
    os="$(uname -s)"
    arch="$(uname -m)"

    case "$os" in
        Linux) os_part="unknown-linux-gnu" ;;
        Darwin) os_part="apple-darwin" ;;
        *) die "unsupported OS: $os. Build from source: https://github.com/$REPO#from-source" ;;
    esac

    case "$arch" in
        x86_64 | amd64) arch_part="x86_64" ;;
        arm64 | aarch64) arch_part="aarch64" ;;
        *) die "unsupported architecture: $arch. Build from source: https://github.com/$REPO#from-source" ;;
    esac

    printf '%s-%s' "$arch_part" "$os_part"
}

# /releases/latest redirects to /releases/tag/<tag>, so the tag can be had from
# the redirect target. That avoids the GitHub API, which is rate-limited per IP
# and would need a JSON parser here.
latest_version() {
    url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")" ||
        die "could not reach GitHub to find the latest release"
    tag="${url##*/}"
    case "$tag" in
        v*) printf '%s' "$tag" ;;
        *) die "no releases found for $REPO" ;;
    esac
}

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        # Not fatal: a failed download is loud anyway, and refusing to install
        # over a missing checksum tool would help nobody.
        say "warning: no sha256sum or shasum found, skipping checksum verification" >&2
        printf 'skip'
    fi
}

main() {
    need curl
    need tar

    target="$(detect_target)"
    version="${INDEKS_VERSION:-$(latest_version)}"
    install_dir="${INDEKS_INSTALL_DIR:-$HOME/.local/bin}"

    stem="$BIN-$version-$target"
    asset="$stem.tar.gz"
    base="https://github.com/$REPO/releases/download/$version"

    say "installing $BIN $version ($target) into $install_dir"

    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT INT TERM

    curl -fsSL -o "$tmp/$asset" "$base/$asset" ||
        die "no release asset $asset — check https://github.com/$REPO/releases"

    # SHA256SUMS is served from the same release as the archive, so this catches
    # a truncated or corrupted download, not a compromised release. Nothing here
    # is signed; verifying provenance means checking the workflow run that built
    # it.
    if curl -fsSL -o "$tmp/SHA256SUMS" "$base/SHA256SUMS"; then
        expected="$(awk -v f="$asset" '{ sub(/^\*/, "", $2); if ($2 == f) print $1 }' "$tmp/SHA256SUMS")"
        actual="$(sha256_of "$tmp/$asset")"
        if [ -z "$expected" ]; then
            say "warning: $asset is not listed in SHA256SUMS, skipping verification" >&2
        elif [ "$actual" = "skip" ]; then
            : # already warned
        elif [ "$expected" != "$actual" ]; then
            die "checksum mismatch for $asset (expected $expected, got $actual)"
        else
            say "checksum ok"
        fi
    else
        say "warning: could not fetch SHA256SUMS, skipping verification" >&2
    fi

    tar xzf "$tmp/$asset" -C "$tmp"
    [ -f "$tmp/$stem/$BIN" ] || die "archive did not contain $stem/$BIN"

    mkdir -p "$install_dir"
    # install(1) rather than cp: it replaces the file rather than writing
    # through it, so upgrading while the old binary is running is safe.
    install -m 755 "$tmp/$stem/$BIN" "$install_dir/$BIN" ||
        die "could not write to $install_dir. Set INDEKS_INSTALL_DIR, or create it first."

    say "installed $install_dir/$BIN"

    case ":$PATH:" in
        *":$install_dir:"*)
            "$install_dir/$BIN" --version
            ;;
        *)
            say ""
            say "$install_dir is not on your PATH. Add it:"
            say "    export PATH=\"$install_dir:\$PATH\""
            ;;
    esac
}

main
