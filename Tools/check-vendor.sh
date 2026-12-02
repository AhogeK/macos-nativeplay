#!/bin/zsh
# Reports drift between the vendored binaries and the local build sources.
# It never changes files. Packaging runs it best-effort; use --strict to fail on drift.
set -euo pipefail
cd "$(dirname "$0")/.."

strict=0
network=1
for arg in "$@"; do
    case "$arg" in
        --strict) strict=1 ;;
        --no-network) network=0 ;;
        -h|--help)
            print -r -- "usage: Tools/check-vendor.sh [--strict] [--no-network]"
            exit 0
            ;;
        *)
            print -u2 -r -- "vendor: unknown option: $arg"
            exit 2
            ;;
    esac
done

drift=0
say() { print -r -- "vendor: $*" }
warn() { print -u2 -r -- "vendor: $*" }

run_with_timeout() {
    local seconds=$1
    shift
    if command -v perl >/dev/null 2>&1; then
        perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"
    else
        "$@"
    fi
}

openssl_version() {
    strings "$1" | sed -n 's/^OpenSSL \([0-9][0-9.]*\) .*/\1/p' | sed -n '1p'
}

libevent_version() {
    strings "$1" | sed -n 's/^\([0-9][0-9.]*\)-stable$/\1/p' | sed -n '1p'
}

nghttp2_version() {
    strings "$1" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true
}

miniupnpc_version() {
    strings "$1" | sed -n 's#.*MiniUPnPc/\([0-9][0-9.]*\).*#\1#p' | sed -n '1p'
}

brew_version() {
    local formula=$1
    brew list --versions "$formula" 2>/dev/null \
        | awk 'NR == 1 {print $2}' \
        | sed 's/_[0-9][0-9]*$//' || true
}

is_newer() {
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$2" ]]
}

report() {
    local name=$1
    local current=$2
    local available=$3
    local source=$4

    if [[ -z "$current" ]]; then
        warn "$name version could not be read from the vendored binary"
        return
    fi
    if [[ -z "$available" ]]; then
        warn "$name build-source version is unavailable; update check skipped"
        return
    fi
    if [[ "$current" == "$available" ]]; then
        say "$name $current ($source matches)"
        return
    fi

    drift=1
    if is_newer "$current" "$available"; then
        say "$name update available: $current -> $available ($source)"
    else
        say "$name differs: vendored $current, $source $available"
    fi
}

openssl=$(openssl_version vendor/openssl/lib/libcrypto.a)
libevent=$(libevent_version vendor/libevent/lib/libevent.a)
nghttp2=$(nghttp2_version vendor/libnghttp2/lib/libnghttp2.a)
miniupnpc=$(miniupnpc_version vendor/miniupnpc/lib/libminiupnpc.a)

chiaki_url=https://github.com/chiaki-ng/chiaki-ng.git
chiaki_pinned=$(git -C vendor/chiaki-ng describe --tags --exact-match 2>/dev/null \
    || git -C vendor/chiaki-ng rev-parse --short HEAD)

if [[ "$chiaki_pinned" == v* ]]; then
    say "chiaki-ng $chiaki_pinned (pinned release)"
else
    warn "chiaki-ng is pinned at commit $chiaki_pinned, not a release tag"
fi

if (( network )); then
    chiaki_latest=$(
        GIT_TERMINAL_PROMPT=0 run_with_timeout 8 git ls-remote --tags --refs "$chiaki_url" 2>/dev/null \
            | awk -F/ '{print $NF}' \
            | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
            | sort -V \
            | tail -1
    ) || true

    if [[ -z "${chiaki_latest:-}" ]]; then
        warn "chiaki-ng upstream check skipped (network unavailable)"
    elif [[ "$chiaki_pinned" == "$chiaki_latest" ]]; then
        say "chiaki-ng latest release is $chiaki_latest"
    else
        drift=1
        say "chiaki-ng update available: $chiaki_pinned -> $chiaki_latest"
    fi
else
    warn "chiaki-ng upstream check skipped (--no-network)"
fi

if command -v brew >/dev/null 2>&1; then
    report openssl "$openssl" "$(brew_version openssl@3)" "Homebrew"
    report libevent "$libevent" "$(brew_version libevent)" "Homebrew"
    report nghttp2 "$nghttp2" "$(brew_version libnghttp2)" "Homebrew"
    report miniupnpc "$miniupnpc" "$(brew_version miniupnpc)" "Homebrew"
else
    warn "Homebrew check skipped (brew not found)"
fi

if (( strict && drift )); then
    warn "dependency drift found; review vendor/VERSIONS.md before rebuilding"
    exit 1
fi
exit 0
