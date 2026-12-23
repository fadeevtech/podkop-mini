#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=/etc/podkop-mini
web=/www/luci-static/resources/view/podkop
test -f "$web/section.js"
sh -n podkop.subscription
mkdir -p /usr/libexec/rpcd
cp podkop.subscription /usr/libexec/rpcd/
chmod 755 /usr/libexec/rpcd/podkop.subscription
echo '{"luci-app-podkop":{"description":"Import Podkop subscription","write":{"ubus":{"podkop.subscription":["fetch","preview"]}}}}' > /usr/share/rpcd/acl.d/podkop-subscriptions.json
sh install-auto.sh
sh install-ui.sh
/etc/init.d/rpcd restart
sleep 2
ubus -v list podkop.subscription
