#!/bin/sh
# Podkop Mini: bootstrap from an immutable, verified GitHub build.
set -eu
umask 077
die() { echo "$*" >&2; exit 1; }
usage() { echo 'sh install.sh [--remote-safe | --remote -safe | --check | --backup-to-pc | --backup-dir /mnt/usb]'; }
remote=0
case "$*" in
    --remote-safe|"--remote -safe") remote=1; set -- --backup-to-pc ;;
esac
mode=${1:---backup-to-pc}
case "$mode" in
    --help|-h) usage; exit 0 ;;
    --check|--backup-to-pc) [ "$#" -le 1 ] || die 'Too many arguments' ;;
    --backup-dir) [ "$#" = 2 ] || { usage; exit 2; } ;;
    *) usage; exit 2 ;;
esac
[ "$(id -u)" = 0 ] && [ -f /etc/openwrt_release ] || die 'Требуется OpenWrt и root'
rev=f51335202453f113d647c98cb2b51cdaa2c60e76
sha=237365221a3a56fb5d887f29dc07f322d98dd952996efdb89f4daeabed2e3a2d
url="https://raw.githubusercontent.com/fadeevtech/podkop-mini/$rev/podkop-openwrt-install.sh"
work=$(mktemp -d /tmp/pke-gh.XXXXXX)
cleanup() {
    rm -f "$work/install.sh" "$work/openwrt.tar.gz" "$work/settings.tar.gz" "$work/backup.tar"
    rmdir "$work" 2>/dev/null || :
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
echo 'Загрузка Podkop Mini с GitHub...'
wget -T 45 -O "$work/install.sh" "$url" || die 'Не удалось скачать установщик'
verify() { printf '%s  %s\n' "$sha" "$work/install.sh" | sha256sum -c - || die 'Ошибка SHA-256 установщика'; }
verify
sh "$work/install.sh" --check
[ "$mode" != --check ] || exit 0
if [ "$mode" = --backup-dir ]; then
    dest=$(readlink -f "$2") || exit 1
    [ -d "$dest" ] || die 'Нет каталога для копии'
    awk -v d="$dest" '$2==d && d ~ /^\/mnt\// && $3 !~ /^(tmpfs|ramfs|overlay|squashfs)$/ {ok=1} END{exit !ok}' /proc/mounts ||
        die 'Укажите точку монтирования накопителя в /mnt'
fi
stamp=$(date +%Y%m%d-%H%M%S)
name="Podkop-$stamp-${work##*.}.tar"
sysupgrade -k -b "$work/openwrt.tar.gz"
gzip -t "$work/openwrt.tar.gz"
(
    cd /
    set -- etc/config etc/openwrt_release
    for p in etc/crontabs etc/podkop etc/podkop-mini etc/podkop-xhttp etc/sing-box etc/xray etc/dropbear etc/wireguard etc/openvpn; do
        if [ -e "$p" ]; then set -- "$@" "$p"; fi
    done
    tar -czf "$work/settings.tar.gz" "$@"
)
gzip -t "$work/settings.tar.gz"
tar -cf "$work/backup.tar" -C "$work" openwrt.tar.gz settings.tar.gz
rm -f "$work/openwrt.tar.gz" "$work/settings.tar.gz"
hash=$(sha256sum "$work/backup.tar")
hash=${hash%% *}
if [ "$mode" = --backup-dir ]; then
    saved="$dest/$name"
    (set -C; cat "$work/backup.tar" >"$saved")
    sync
    printf '%s  %s\n' "$hash" "$saved" | sha256sum -c - || die 'Ошибка проверки копии'
    echo "Копия сохранена: $saved"
else
    host=$(printf '%s\n' "${SSH_CONNECTION:-}" | awk '{print $3}')
    port=$(printf '%s\n' "${SSH_CONNECTION:-}" | awk '{print $4}')
    case "$host" in ''|*[!0-9.]*) host=192.168.1.1 ;; esac
    case "$port" in ''|*[!0-9]*) port=22 ;; esac
    echo 'Выполните в PowerShell на ПК. При необходимости замените адрес и порт.'
    echo 'Архив содержит ключи и пароли. Храните его в защищённом месте.'
    printf 'scp.exe -O -P %s root@%s:%s/backup.tar "$HOME\\%s"; if ($LASTEXITCODE -eq 0) { (Get-FileHash -Algorithm SHA256 -LiteralPath "$HOME\\%s").Hash }\n' "$port" "$host" "$work" "$name" "$name"
    printf 'Вставьте SHA-256 с ПК и нажмите Enter (ожидание 15 минут): '
    IFS= read -r -t 900 answer || die 'Нет подтверждения копии, установка отменена'
    answer=${answer%"$(printf '\r')"}
    [ "$(printf '%s' "$answer" | tr A-F a-f)" = "$hash" ] || die 'SHA-256 копии не совпадает, установка отменена'
fi
rm -f "$work/backup.tar"
echo 'Копия проверена. Запускаю установку.'
verify
if [ "$remote" = 0 ]; then sh "$work/install.sh"; exit; fi
# Keep the verified package transaction open until the operator commits.
# Only these pinned payloads have the expected hooks. Refuse layout changes.
guard=$(mktemp -d /tmp/podkop-remote.XXXXXX)
export guard
cat >"$guard/hooks" <<'HOOKS'
set -eu
router="$bundle/install-router.sh"
[ "$(grep -cx 'armed=1' "$router")" = 1 ]
[ "$(grep -cx 'armed=0' "$router")" = 2 ]
[ "$(grep '^armed=' "$router" | tr '\n' ' ')" = 'armed=0 armed=1 armed=0 ' ]
# A feed can shadow a repacked IPK of the same version even with --nodeps.
# Resolve rollback IPKs only from the saved files, with no external lists.
printf 'dest root /\nlists_dir ext %s\n' "$guard" >"$guard/offline.conf"
sed -i '
s|opkg install --force-downgrade --force-reinstall|opkg -f "$guard/offline.conf" --nodeps install --force-downgrade --force-reinstall|g
/^armed=1$/a . "$guard/start"
/^armed=1$/,$ {
  /^armed=0$/i . "$guard/wait"
}
' "$router"
grep -Fxq '. "$guard/start"' "$router"
grep -Fxq '. "$guard/wait"' "$router"
sh -n "$router"
HOOKS
cat >"$guard/start" <<'START'
remote_now() { cut -d. -f1 /proc/uptime; }
remote_end=$(($(remote_now)+600))
echo "Таймер запущен. На установку и подтверждение отведено 600 секунд."
START
cat >"$guard/wait" <<'WAIT'
remote_check() {
    if [ "$running" = 1 ]; then podkop_running || return 1; fi
    dig +tries=1 +time=4 +short raw.githubusercontent.com A | grep -Eq '^[0-9]+\.' &&
        curl -fsS --max-time 12 -o /dev/null "$remote_url"
}
remote_check || fail "Не прошла проверка Podkop, DNS или HTTPS"
[ "$(remote_now)" -lt "$remote_end" ] || fail "Время истекло"
mkdir "$guard/ready"
say "Проверьте доступ через AnyDesk. Для подтверждения выполните в SSH:"
say "sh $guard/confirm"
while [ "$(remote_now)" -lt "$remote_end" ]; do
    if [ -d "$guard/ready/request" ]; then
        remote_check || fail "Повторная проверка не пройдена"
        [ "$(remote_now)" -lt "$remote_end" ] || break
        say "Подтверждение принято."
        return 0
    fi
    sleep 2
done
fail "Нет подтверждения за 10 минут. Откат."
WAIT
cat >"$guard/confirm" <<'CONFIRM'
set -eu
cd "$(dirname "$0")"
[ -d ready ] && [ ! -f result ] || { echo "Нет ожидающей установки"; exit 1; }
mkdir ready/request
echo "Запрос отправлен. Дождитесь результата."
n=0
while [ ! -f result ]; do
    n=$((n+1))
    [ "$n" -lt 45 ] || { echo "Проверьте журнал: cat $PWD/log"; exit 1; }
    sleep 1
done
tail -n 8 log
exit "$(cat result)"
CONFIRM
[ "$(grep -Fxc 'sh "$bundle/install-router.sh" "$@"' "$work/install.sh")" = 1 ] || die 'Неизвестный формат сборки'
sed '/^sh "\$bundle\/install-router.sh" /i . "$guard/hooks"' "$work/install.sh" >"$guard/run"
grep -Fxq '. "$guard/hooks"' "$guard/run" || die 'Не удалось включить защиту'
export remote_url="$url"
echo "Журнал и команда подтверждения: cat $guard/log"
(
    trap '' HUP
    trap - EXIT INT TERM
    rc=0
    if command -v setsid >/dev/null; then
        setsid sh "$guard/run" || rc=$?
    else
        sh "$guard/run" || rc=$?
    fi
    rm -f "$guard/offline.conf" "$guard/run" "$guard/hooks" "$guard/start" "$guard/wait"
    if [ "$rc" = 0 ]; then echo "Установка подтверждена."; else echo "Установка не подтверждена. Проверьте журнал восстановления."; fi
    echo "$rc" >"$guard/status"
    mv "$guard/status" "$guard/result"
) </dev/null >"$guard/log" 2>&1 &
echo "Установка продолжится в фоне. Не перезагружайте роутер."
