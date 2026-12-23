#!/bin/sh
set -eu
cd "$(dirname "$0")"
d=/etc/podkop-mini
sh -n schedule
sed '/^        selector)$/s/selector)/selector|subscription)/
    /option sub_url/d
    /list selector_proxy_links.*MASKED/a\        -e "/option sub_url/c\\\\\\toption sub_url MASKED" \\
' /usr/bin/podkop >"$d/podkop.new"
grep -q 'selector|subscription)' "$d/podkop.new"
grep -q 'option sub_url' "$d/podkop.new"
sh -n "$d/podkop.new"
chmod 755 "$d/podkop.new"
mv "$d/podkop.new" /usr/bin/podkop
cp merge.uc health.jq schedule dashboard-control "$d/"
chmod 600 "$d/merge.uc" "$d/health.jq"
chmod 700 "$d/schedule" "$d/dashboard-control"
cp podkop.subscription-dashboard /usr/libexec/rpcd/
chmod 755 /usr/libexec/rpcd/podkop.subscription-dashboard
echo '{"luci-app-podkop":{"description":"Manage Podkop subscriptions","write":{"ubus":{"podkop.subscription-dashboard":["status","select","auto","refresh"]}}}}' > /usr/share/rpcd/acl.d/podkop-subscription-dashboard.json
mkdir -p /etc/crontabs
if ! grep -qsF "$d/schedule" /etc/crontabs/root; then
    (umask 077; printf '\n* * * * * %s/schedule cron >/dev/null 2>&1\n' "$d" >> /etc/crontabs/root)
fi
/etc/init.d/cron enable
