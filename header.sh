#!/bin/sh
set -eu
umask 077
bundle=$(mktemp -d /tmp/podkop-install.XXXXXX)
trap 'find "$bundle" -type f -exec rm -f {} \;; rmdir "$bundle/subscriptions" "$bundle" 2>/dev/null || true' EXIT
# Binary protocol over ssh -T. No installer code runs until the PC acknowledges both files.
if [ "${1:-}" = --backup-to-pc ]; then
    [ "$#" = 1 ] && [ ! -t 1 ] || { echo "Run the Windows installer with -BackupTo" >&2; exit 2; }
    [ "$(id -u)" = 0 ] && [ -f /etc/openwrt_release ] || exit 2
    command -v sysupgrade >/dev/null
    send_snapshot() {
        gzip -t "$1"
        digest=$(sha256sum "$1")
        digest=${digest%% *}
        size=$(wc -c <"$1")
        printf 'PKE1 %s %s %s\n' "$2" "$size" "$digest"
        cat "$1"
        IFS= read -r -t 180 ack || exit 3
        [ "$ack" = "SAVED $digest" ] || exit 3
        rm -f "$1"
    }
    sysupgrade -k -b "$bundle/openwrt.tar.gz" >&2
    send_snapshot "$bundle/openwrt.tar.gz" openwrt
    (
        cd /
        set -- etc/config etc/openwrt_release
        for path in etc/crontabs etc/podkop etc/podkop-mini etc/podkop-xhttp etc/sing-box etc/xray etc/dropbear etc/wireguard etc/openvpn; do
            if [ -e "$path" ]; then set -- "$@" "$path"; fi
        done
        tar -czf "$bundle/settings.tar.gz" "$@" >&2
    )
    send_snapshot "$bundle/settings.tar.gz" settings
    set -- install
fi
if command -v base64 >/dev/null; then
    sed '1,/^__PODKOP_ARCHIVE__$/d' "$0" | base64 -d >"$bundle/archive.tar.gz"
else
sed '1,/^__PODKOP_ARCHIVE__$/d' "$0" | LC_ALL=C awk '
    BEGIN { alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" }
    {
        for (i=1; i<=length($0); i++) {
            ch=substr($0,i,1)
            if (ch=="=") exit
            n=index(alphabet,ch)-1
            if (n<0) exit 1
            value=value*64+n
            bits+=6
            if (bits>=8) {
                bits-=8
                divisor=2^bits
                byte=int(value/divisor)
                printf "%c", byte
                value-=byte*divisor
            }
        }
    }
' >"$bundle/archive.tar.gz"
fi
tar -xzf "$bundle/archive.tar.gz" -C "$bundle"
rm -f "$bundle/archive.tar.gz"
sh "$bundle/install-router.sh" "$@"
exit
__PODKOP_ARCHIVE__
