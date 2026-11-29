#!/usr/bin/env bash
# Installs a release that GitHub Actions built, restarts the API and checks that it
# answers. Run it on the server, from the checkout, as the service's user:
#
#   ./scripts/deploy.sh v2026.12.01     install that release
#   ./scripts/deploy.sh v2026.11.20     roll back: same thing, with an older tag
#   ./scripts/deploy.sh server-built    go back to the last binary the server compiled
#
# It fast-forwards the checkout to the tag (for Public/ and Resources/), puts the
# binary where the service's ExecStart expects it (.build/release/Run), and asks
# for sudo only to restart the service and read its logs. If the API doesn't answer
# after the restart, it puts the previous binary back and restarts again.
#
# Downloaded releases are kept in ~/medo-delirio-api-releases, the latest 5 of them.

set -euo pipefail

main() {
    local repo=rafaelclaycon/medo-delirio-api
    local service=medo-delirio-api
    local checkout
    checkout=$(cd "$(dirname "$0")/.." && pwd)
    local binary=$checkout/.build/release/Run
    local releases=$HOME/medo-delirio-api-releases
    local health_url=http://127.0.0.1:8080/api/v2/status-check
    local keep=5

    local tag=${1:-}
    if [[ -z $tag ]]; then
        echo "Usage: $0 <tag>, for example $0 v2026.12.01" >&2
        exit 64
    fi

    # As root, git and the binary copy would leave root-owned files in someone else's
    # checkout, and sudo moves $HOME to /root. Root is fine where root owns the checkout.
    local owner
    owner=$(stat -c %U "$checkout")
    if [[ $(id -u) -eq 0 && $owner != root ]]; then
        echo "Run this as $owner, without sudo: it asks for sudo itself, only to restart the service." >&2
        exit 1
    fi

    mkdir -p "$releases"
    local current
    current=$(cat "$releases/current" 2>/dev/null || true)

    # Keep the binary that's running now, unless it's a release we already have.
    if [[ -f $binary ]] && ! { [[ -n $current ]] && cmp -s "$binary" "$releases/$current/Run"; }; then
        echo "Keeping the current binary as 'server-built'."
        mkdir -p "$releases/server-built"
        cp -p "$binary" "$releases/server-built/Run"
        current=server-built
    fi

    if [[ ! -f $releases/$tag/Run ]]; then
        if [[ $tag == server-built ]]; then
            echo "There's no server-built binary saved in $releases." >&2
            exit 1
        fi
        download "$repo" "$tag" "$releases/$tag"
    fi

    if [[ $tag != server-built ]]; then
        echo "Updating the checkout to $tag."
        git -C "$checkout" fetch --quiet --tags origin
        # Only moves forward: on a rollback the checkout stays where it is.
        git -C "$checkout" merge --ff-only --quiet "$tag"
    fi

    install_release "$releases/$tag" "$binary"
    echo "$tag" > "$releases/current"
    echo "Restarting $service on $tag."
    sudo systemctl restart "$service"

    if answers "$health_url"; then
        echo "✅ $tag is live (it was ${current:-unknown})."
        prune "$releases" "$keep" "$tag" "$current"
        return
    fi

    echo "❌ The API didn't answer after the restart. Its latest logs:" >&2
    sudo journalctl -u "$service" -n 30 --no-pager >&2 || true
    if [[ -n $current && -f $releases/$current/Run ]]; then
        echo "Putting $current back." >&2
        install_release "$releases/$current" "$binary"
        echo "$current" > "$releases/current"
        sudo systemctl restart "$service"
        if answers "$health_url"; then
            echo "$current is running again." >&2
        else
            echo "$current doesn't answer either. Check the service." >&2
        fi
    fi
    exit 1
}

# Downloads a release, checks its checksum and that the server has every library it
# links, and saves the binary (and its backtracer, if it has one) in $3.
download() {
    local repo=$1 tag=$2 destination=$3
    local asset=medo-delirio-api-$tag-linux-x86_64.tar.gz
    local base=https://github.com/$repo/releases/download/$tag
    local tmp
    tmp=$(mktemp -d)
    # shellcheck disable=SC2064 # expand $tmp now: it's local to this function
    trap "rm -rf '$tmp'" EXIT

    echo "Downloading $asset."
    curl -fsSL --retry 3 -o "$tmp/$asset" "$base/$asset"
    curl -fsSL --retry 3 -o "$tmp/$asset.sha256" "$base/$asset.sha256"
    (cd "$tmp" && sha256sum --check --quiet "$asset.sha256")
    tar -xzf "$tmp/$asset" -C "$tmp"

    local missing
    missing=$(ldd "$tmp/Run" | grep 'not found' || true)
    if [[ -n $missing ]]; then
        echo "The server is missing libraries this binary needs:" >&2
        echo "$missing" >&2
        exit 1
    fi

    mkdir -p "$destination"
    mv "$tmp/Run" "$destination/Run"
    chmod 755 "$destination/Run"
    if [[ -f $tmp/swift-backtrace-static ]]; then
        mv "$tmp/swift-backtrace-static" "$destination/swift-backtrace-static"
        chmod 755 "$destination/swift-backtrace-static"
    fi
}

# Swaps in the release's binary, and its backtracer, with renames, so the running
# process keeps its own copy until the restart.
#
# The Swift runtime inside a release's Run looks for the backtracer, which prints a
# stack trace on a crash, at libexec/swift/linux/swift-backtrace next to the binary.
# A release without one (the first, v2026.11.28, or server-built, which uses the
# toolchain's) gets the old one removed, since a backtracer must match its runtime.
install_release() {
    local release=$1 binary=$2
    local backtracer
    backtracer=$(dirname "$binary")/libexec/swift/linux/swift-backtrace
    swap_in "$release/Run" "$binary"
    if [[ -f $release/swift-backtrace-static ]]; then
        swap_in "$release/swift-backtrace-static" "$backtracer"
    else
        rm -f "$backtracer"
    fi
}

swap_in() {
    local source=$1 target=$2
    mkdir -p "$(dirname "$target")"
    cp "$source" "$target.new"
    chmod 755 "$target.new"
    mv -f "$target.new" "$target"
}

# Startup runs the migrations, so give it up to a minute. Refused connections while
# it starts are expected, so curl stays quiet about them.
answers() {
    local url=$1
    for _ in $(seq 1 60); do
        if curl -fs -o /dev/null --max-time 2 "$url"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

# Keeps the newest $2 releases, plus the live one, the one before it and the
# server-built one.
prune() {
    local releases=$1 keep=$2 live=$3 previous=$4
    local old
    ls -1t "$releases" | { grep '^v' || true; } | tail -n +$((keep + 1)) | while read -r old; do
        if [[ $old != "$live" && $old != "$previous" ]]; then
            rm -rf "${releases:?}/$old"
        fi
    done
}

main "$@"
