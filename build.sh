#!/bin/sh
set -eu
cd "$(dirname "$0")"
file=podkop-openwrt-install.sh
tmp=$(mktemp -d)
trap 'rm -f "$tmp/data.tgz" "$tmp/b64"; rmdir "$tmp"' EXIT
for script in install-router.sh setup-addon.sh subscriptions/*.sh subscriptions/schedule subscriptions/dashboard-control subscriptions/podkop.subscription*; do
    sh -n "$script"
done
tar -czf "$tmp/data.tgz" install-router.sh setup-addon.sh assets.txt subscriptions
base64 "$tmp/data.tgz" > "$tmp/b64"
cat header.sh "$tmp/b64" > "$file"
sha256sum "$file" | cut -d' ' -f1 > "$file.sha256"
echo "Set rev and sha in install.sh after committing the bundle."
