#!/bin/sh
set -eu
cd "$(dirname "$0")"
web=/www/luci-static/resources/view/podkop
sed '/require view.podkop.subscriptions as subscriptions/d
     /subscriptions.attach(section/d
     /o.retain=true; .*keep subscription links/d
     /o.depends("proxy_config_type", "selector");/a\  o.retain=true; // keep subscription links
     /^"require form";/a "require view.podkop.subscriptions as subscriptions";
     /o.value("url",/a\  subscriptions.attach(section, o);
' "$web/section.js" >"$web/section.js.new"
test "$(grep -c 'subscriptions.attach(section, o)' "$web/section.js.new")" = 1
grep -q 'require view.podkop.subscriptions as subscriptions' "$web/section.js.new"
cp subscriptions.js "$web/subscriptions.js.new"
chmod 644 "$web/section.js.new" "$web/subscriptions.js.new"
mv "$web/subscriptions.js.new" "$web/subscriptions.js"
mv "$web/section.js.new" "$web/section.js"
sed -i 's/if (section.proxy_config_type === "selector")/if (["subscription","selector"].includes(section.proxy_config_type))/' "$web/main.js"
grep -q '"subscription","selector"' "$web/main.js"
cp dashboard-subscription.js "$web/"
chmod 644 "$web/dashboard-subscription.js"
if ! grep -q 'subscriptionDashboard.render' "$web/dashboard.js"; then
    sed -i '/^"require form";/a "require view.podkop.dashboard-subscription as subscriptionDashboard";
      s/return main.DashboardTab.render();/return E("div", {}, [subscriptionDashboard.render(), main.DashboardTab.render()]);/
    ' "$web/dashboard.js"
fi
# Use the new controls for main while retaining the other dashboard cards.
sed -i 's/const renderedWidgets = sectionsWidget.data.map(/const renderedWidgets = sectionsWidget.data.filter((section) => !section.subscription).map(/;
    /subscription: section\[".name"\]/d
    /if (\["subscription","selector"\].includes(section.proxy_config_type))/,/displayName: section\[".name"\]/ {
        /withTagSelect: true,/i\          subscription: section[".name"] === "main" \&\& section.proxy_config_type === "subscription",
    }
' "$web/main.js"
