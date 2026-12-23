#!/bin/sh
# Run on OpenWrt with LuCI. No network access or changes to UCI.
set -eu
cd "$(dirname "$0")"
mixed() {
    cat <<'FEED'
vless://demo@example.org:443?type=xhttp
vless://demo@example.org:443?type=%78http&security=reality
vless://demo@example.org:443?type=tcp&pqv=demo
trojan://demo@example.org:443?security=tls&type=tcp#A
trojan://demo@example.org:443?security=tls&type=tcp#B
vless://demo@example.org:443?type=ws
ss://YWVzLTI1Ni1nY206ZGVtbw==@example.org:443
FEED
}
check() {
    ucode subscriptions/merge.uc --preview | jq -e '(.links|length)==3 and .duplicates==1 and .skipped==3'
}
mixed | check
mixed | base64 -w 0 | check
if mixed | head -n 3 | ucode subscriptions/merge.uc --preview 2>/dev/null; then exit 1; fi
echo 'Feed filters OK'
