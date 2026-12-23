#!/bin/sh
# Run with sh test-remote-safe.sh ./install.sh. No root, network or packages.
set -eu
umask 077
src=${1:-./install.sh}
base=$(mktemp -d)
trap 'rm -rf "$base"' EXIT
# Exercise the exact transaction hooks in a fake package transaction.
for name in hooks start wait confirm; do
    tag=$(echo "$name" | tr a-z A-Z)
    awk -v t="$tag" '$0==t {exit} p {print} index($0,"<<" sprintf("%c",39) t sprintf("%c",39)) {p=1}' "$src" >"$base/$name"
    test -s "$base/$name"
done
for scenario in commit timeout dns https stopped late; do
    guard="$base/$scenario"
    export guard scenario
    mkdir "$guard"
    cp "$base/start" "$base/wait" "$base/confirm" "$guard/"
    bundle=$guard
    cat >"$bundle/install-router.sh" <<'ROUTER'
set -eu
fail() { echo "$*"; exit 1; }
say() { echo "$*"; }
armed=0
trap 'echo "$armed" >"$guard/armed"' EXIT
running=1
remote_url=https://example.invalid
podkop_running() { [ "$scenario" != stopped ]; }
dig() { [ "$scenario" = dns ] || echo 192.0.2.1; }
curl() { [ "$scenario" != https ]; }
armed=1
remote_now() {
    if [ "$scenario" = timeout ] || { [ "$scenario" = late ] && [ -d "$guard/ready/request" ]; }; then
        echo "$remote_end"
    else
        echo "$((remote_end-1))"
    fi
}
sleep() {
    case "$scenario" in
        commit|late) mkdir "$guard/ready/request" ;;
        *) fail "unexpected wait" ;;
    esac
}
armed=0
ROUTER
    ( . "$base/hooks" )
    if sh "$guard/confirm" >/dev/null 2>&1; then exit 1; fi
    rc=0
    sh "$bundle/install-router.sh" >"$guard/log" 2>&1 || rc=$?
    echo "$rc" >"$guard/result"
    case "$scenario" in
        commit) test "$rc" = 0 && test "$(cat "$guard/armed")" = 0 || exit 1 ;;
        *) test "$rc" = 1 && test "$(cat "$guard/armed")" = 1 || exit 1 ;;
    esac
    if sh "$guard/confirm" >/dev/null 2>&1; then exit 1; fi
    echo "$scenario OK"
done
