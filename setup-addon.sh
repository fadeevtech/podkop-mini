#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=/etc/podkop-mini
mkdir -p "$d"
echo "mini-1.0.0" >"$d/version"
sh subscriptions/install.sh
/etc/init.d/cron restart
