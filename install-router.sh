#!/bin/sh
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")"
fail() { printf 'Ошибка: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }
mode=${1:-install}
case "$mode" in install|--check) ;; *) fail "Используйте без аргументов или с --check";; esac
[ "$(id -u)" = 0 ] || fail "Запустите от root"
[ -r /etc/openwrt_release ] || fail "Требуется OpenWrt"
. /etc/openwrt_release
[ "${DISTRIB_ID:-}" = OpenWrt ] || fail "Поддерживается официальная OpenWrt"
case "${DISTRIB_RELEASE:-}" in
    25.12.*) pm=apk; ext=apk ;;
    24.10.*) pm=opkg; ext=ipk ;;
    *) fail "Для этой сборки нужны OpenWrt 24.10.x или 25.12.x. Обнаружена ${DISTRIB_RELEASE:-неизвестная версия}" ;;
esac
command -v "$pm" >/dev/null || fail "Менеджер $pm отсутствует"
arch="${DISTRIB_ARCH:-}"
engine="podkop-engine_1.14.10-r34_openwrt_$arch.$ext"
grep -qF " $engine " assets.txt || fail "Нет пакета движка для архитектуры $arch"
if [ "$pm" = apk ]; then
    installed() { apk list --installed "$1" 2>/dev/null | awk -v p="$1-" 'index($1,p)==1 && substr($1,length(p)+1,1)~/[0-9]/{print substr($1,length(p)+1);exit}'; }
    upstream='podkop-0.7.24-r1.apk'
    luci='luci-app-podkop-0.7.24-r1.apk'
else
    installed() { opkg status "$1" | awk '/^Version:/{print $2; exit}'; }
    upstream='podkop-v0.7.24-r1-all.ipk'
    luci='luci-app-podkop-v0.7.24-r1-all.ipk'
fi
i18n="luci-i18n-podkop-ru-0.7.24.$ext"
podkop_version=$(installed podkop)
luci_version=$(installed luci-app-podkop)
engine_version=$(installed podkop-engine)
check_version() {
    case "${1#v}" in
        ''|0.7.24|0.7.24-r1) ;;
        0.7.*)
            patch=${1#v0.7.}; patch=${patch#0.7.}; patch=${patch%%-*}
            case "$patch" in ''|*[!0-9]*) fail "Неизвестная версия $2: $1";; esac
            [ "$patch" -lt 24 ] || fail "Версия $2 $1 новее проверенной. Автоматическое понижение отключено" ;;
        *) fail "Автоматическая миграция $2 $1 не поддерживается" ;;
    esac
}
check_version "$podkop_version" Podkop
check_version "$luci_version" LuCI
[ -z "$engine_version" ] || [ "$engine_version" = 1.14.10-r34 ] ||
    fail "Уже установлен podkop-engine $engine_version. Для него этот установщик не проверен"
[ -z "$(installed podkop-engine-full)" ] || fail "Установлен podkop-engine-full. Нужна отдельная миграция"
if [ -z "$podkop_version" ] && [ -f /etc/config/podkop ]; then
    fail "Осталась конфигурация Podkop без установленного пакета. Сначала проверьте её версию"
fi
if [ -n "$(uci changes podkop 2>/dev/null)" ]; then fail "Есть несохранённые изменения Podkop"; fi
available=$(df -Pk /overlay 2>/dev/null | awk 'END{print $4}')
[ -n "$available" ] || available=$(df -Pk / | awk 'END{print $4}')
[ ! -e /etc/podkop-xhttp ] && [ ! -e /etc/init.d/podkop-xhttp ] || fail "Обнаружен Extended. Установка поверх него остановлена во избежание конфликта служб."
if uci -q show podkop | grep -Eiq "[?&]((type|network|transport)=(xhttp|splithttp)|pqv=)"; then fail "В конфигурации есть XHTTP или PQV. Выберите совместимые узлы."; fi
minimum=8192
if [ "$pm" = apk ] && [ -z "$engine_version" ]; then minimum=49152; fi
# IPK installs get an exact payload/overlay calculation after verified downloads.
# No files from the installed provider are removed until recovery is prepared.
if [ "$pm" = opkg ] && [ -n "$podkop_version" ]; then minimum=4096; fi
[ "$available" -ge "$minimum" ] || fail "Свободно ${available} КиБ. Установщику нужно не менее ${minimum} КиБ"
tmpfree=$(df -Pk /tmp | awk 'END{print $4}')
need=8192
if [ -z "$engine_version" ]; then need=24576; fi
[ "$tmpfree" -ge "$need" ] || fail "Недостаточно места в /tmp, нужно $need КиБ"
say "OpenWrt $DISTRIB_RELEASE · $arch · $pm · Podkop ${podkop_version:-нет}"
if [ "$mode" = --check ]; then
    say "Предварительная проверка пройдена. Точный расчёт места для IPK и доступность зависимостей проверяются при установке до остановки Podkop."
    exit
fi

work=$(mktemp -d /tmp/podkop-router.XXXXXX)
# Keep exact installed IPKs, including a locally patched build, for offline recovery.
save_ipk(){
    local name="$1" info="/usr/lib/opkg/info/$1" part path
    mkdir -p "$work/repack/control"
    for part in control conffiles postinst postinst-pkg preinst prerm prerm-pkg postrm; do
        if [ -f "$info.$part" ]; then cp "$info.$part" "$work/repack/control/$part"; fi
    done
    test -s "$work/repack/control/control"
    while IFS= read -r path; do
        if [ -f "$path" ] || [ -L "$path" ]; then printf '%s\n' "${path#/}"; fi
    done < "$info.list" >"$work/paths"
    test -s "$work/paths" || fail "No files in $info.list. Cannot prepare rollback for $name. Check opkg files $name."
    # At the peak, the inner payload and the completed recovery IPK coexist.
    # Count writable file sizes conservatively; do not rely on compression ratio.
    local raw_kib
    raw_kib=$(while IFS= read -r path; do du -k "/$path"; done <"$work/paths" | awk '{n+=$1}END{print n+256}')
    check_tmp "$((2*raw_kib+8192))"
    (cd "$work/repack"
     printf '2.0\n' >debian-binary
     tar -czf control.tar.gz -C control .
     sed -i 's|^|./|' "$work/paths"
     tar -czf data.tar.gz -C / -T "$work/paths"
     tar -czf "$work/old/$name.ipk" debian-binary control.tar.gz data.tar.gz
     rm -f data.tar.gz control.tar.gz
     rm -f control/*)
}
save_package(){
    local name="$1" ver
    ver=$(installed "$name")
    if [ -z "$ver" ]; then echo "$name" >>"$work/absent"; return; fi
    if [ "$pm" = opkg ]; then save_ipk "$name"; return; fi
    if grep -qF " $name-$ver.apk " assets.txt; then
        fetch "$name-$ver.apk"
        cp "$work/$name-$ver.apk" "$work/old/"
    else
        (cd "$work/old"; apk fetch "$name=$ver") ||
            fail "Недоступен точный пакет $name=$ver для отката. Podkop продолжает работать."
    fi
}
health(){
    for n in $(seq 1 180); do
        if podkop_running && { [ "$(uci -q get podkop.main.proxy_config_type)" != subscription ] ||
            podkop clash_api get_proxies 2>/dev/null | jq -e '.proxies["main-out"].type=="Selector"' >/dev/null; }; then
            return 0
        fi
        sleep 2
    done
    return 1
}
restore_enabled(){
    if [ -x /etc/init.d/podkop ]; then
        if [ "$autostart" = 1 ]; then /etc/init.d/podkop enable; else /etc/init.d/podkop disable; fi
    fi
}
finish(){
    rc=$?
    trap - EXIT INT TERM HUP
    set +e
    if [ "$armed" = 1 ]; then
        say "Сбой. Восстанавливаю Podkop из $backup"
        failed=0
        if [ -x /etc/init.d/podkop ]; then /etc/init.d/podkop stop >/dev/null 2>&1; fi
        if [ "$packages" = 1 ]; then
            while read -r name; do
                [ -n "$(installed "$name")" ] || continue
                if [ "$pm" = opkg ]; then opkg remove --force-depends "$name" || failed=1
                else apk del "$name" || failed=1; fi
            done <"$work/absent"
            set -- "$work/old/"*."$ext"
            if [ -f "$1" ]; then
                if [ "$pm" = apk ]; then apk add --allow-untrusted "$@" || failed=1
                else
                    # Restore the exact local provider before Podkop dependencies
                    # are resolved. Otherwise opkg can fetch a repository sing-box
                    # first and install the saved (possibly patched) copy again.
                    for name in sing-box sing-box-tiny podkop-engine; do
                        if [ -f "$work/old/$name.ipk" ]; then
                            opkg install --force-downgrade --force-reinstall "$work/old/$name.ipk" || failed=1
                        fi
                    done
                    set --
                    for file in "$work/old/"*.ipk; do
                        case "${file##*/}" in sing-box.ipk|sing-box-tiny.ipk|podkop-engine.ipk) continue;; esac
                        set -- "$@" "$file"
                    done
                    if [ "$#" -gt 0 ]; then opkg install --force-downgrade --force-reinstall "$@" || failed=1; fi
                fi
            fi
        fi
        while read -r path; do rm -f "/$path"; done <"$work/missing"
        tar -xzf "$backup" -C / || failed=1
        if [ "$addon_present" = 0 ]; then rm -rf /etc/podkop-mini; fi
        restore_enabled || failed=1
        if [ "$cron_enabled" = 0 ]; then /etc/init.d/cron disable; fi
        if [ "$cron_running" = 1 ]; then /etc/init.d/cron restart; else /etc/init.d/cron stop; fi
        /etc/init.d/rpcd restart
        if [ "$running" = 1 ]; then /etc/init.d/podkop restart && health || failed=1; fi
        if [ "$failed" = 1 ]; then
            say "Откат неполный. Проверьте службу. Файлы восстановления сохранены в $work"
            exit 1
        fi
        say "Прежнее состояние Podkop восстановлено."
        rc=1
    fi
    rm -f "$work"/old/* "$work"/repack/control/* "$work"/repack/*.gz "$work"/repack/debian-binary
    rmdir "$work/repack/control" "$work/repack" "$work/old" 2>/dev/null
    rm -f "$work"/*
    rmdir "$work" 2>/dev/null
    if [ -n "${backup:-}" ] && { [ "${backup_ready:-0}" = 0 ] ||
        { [ "$rc" -ne 0 ] && [ "$armed" = 0 ]; }; }; then rm -f "$backup"; fi
    exit "$rc"
}
armed=0
packages=0
addon_present=0
if [ -e /etc/podkop-mini ] || [ -L /etc/podkop-mini ]; then addon_present=1; fi
mkdir "$work/old"
: >"$work/absent"
trap finish EXIT
trap 'exit 1' INT TERM HUP

fetch() {
    local row hash url source_file
    row=$(awk -v name="$1" '$2==name{print $1, $3; exit}' assets.txt)
    [ -n "$row" ] || fail "Файл $1 отсутствует в манифесте"
    hash=${row%% *}
    url=${row#* }
    if [ -n "${PODKOP_PACKAGE_DIR:-}" ] && [ -f "$PODKOP_PACKAGE_DIR/$1" ]; then
        source_file="$PODKOP_PACKAGE_DIR/$1"
        # A root-owned, non-writable cache on the same filesystem need not be
        # duplicated in tmpfs. Never link an untrusted or symbolic cache entry.
        if ln "$source_file" "$work/$1" 2>/dev/null &&
            [ "$(find "$work/$1" -maxdepth 0 -type f -user 0 ! -perm -020 ! -perm -002)" = "$work/$1" ]; then :
        else
            rm -f "$work/$1"
            cp "$source_file" "$work/$1"
        fi
    else
        wget -q -T 20 -O "$work/$1" "$url" || fail "Не удалось загрузить $1. Можно передать его через PODKOP_PACKAGE_DIR=/путь"
    fi
    printf '%s  %s\n' "$hash" "$work/$1" | sha256sum -c - || fail "Не совпала SHA-256 для $1"
}
# OpenWrt IPK Installed-Size is in bytes. Read it only from a verified package.
package_kib() {
    local bytes
    tar -xzOf "$1" ./control.tar.gz >"$work/package-control.tar.gz"
    bytes=$(tar -xzOf "$work/package-control.tar.gz" ./control | awk '/^Installed-Size:/{print $2;exit}')
    rm -f "$work/package-control.tar.gz"
    case "$bytes" in ''|*[!0-9]*) fail "Нет размера установленного пакета $1";; esac
    echo $(((bytes+1023)/1024))
}
disk_free() {
    df -Pk /etc | awk 'END{print $4}'
}
check_tmp() {
    local free mem
    free=$(df -Pk /tmp | awk 'END{print $4}')
    mem=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
    [ "$free" -ge "$1" ] || fail "Недостаточно места в /tmp: $free КиБ, нужно $1 КиБ"
    [ "${mem:-0}" -ge "$1" ] || fail "Недостаточно доступной RAM: ${mem:-0} КиБ, нужно $1 КиБ"
}
provider_credit() {
    local path=/usr/bin/sing-box fs
    [ -z "$engine_version" ] || { echo 0; return; }
    if [ -z "$(installed sing-box)$(installed sing-box-tiny)" ]; then echo 0; return; fi
    fs=$(awk '$2=="/"{print $3;exit}' /proc/mounts)
    case "$fs" in
        overlay|overlayfs) path=/overlay/upper/usr/bin/sing-box ;;
        ext4|f2fs|ubifs) ;;
        *) echo 0; return ;;
    esac
    if [ -f "$path" ] && [ ! -L "$path" ]; then du -k "$path" | awk '{print $1}'; else echo 0; fi
}
mkdir -p /tmp/podkop-subscriptions
exec 9>/tmp/podkop-subscriptions/lock
tries=0
until flock -n 9; do
    tries=$((tries+1))
    [ "$tries" -lt 120 ] || fail "Планировщик занят"
    sleep 1
done
set --
if [ "${podkop_version#v}" != 0.7.24-r1 ]; then fetch "$upstream"; set -- "$@" "$work/$upstream"; fi
if [ "${luci_version#v}" != 0.7.24-r1 ]; then fetch "$luci"; set -- "$@" "$work/$luci"; fi
if [ -z "$(installed luci-i18n-podkop-ru)" ]; then fetch "$i18n"; set -- "$@" "$work/$i18n"; fi
if [ -z "$engine_version" ]; then fetch "$engine"; set -- "$@" "$work/$engine"; fi

backup="/root/podkop-backup-$(date +%Y%m%d-%H%M%S).tar.gz"
set_backup() {
    list="$work/backup-list"
    for path in etc/config/podkop etc/config/dhcp etc/config/sing-box etc/config/luci \
      etc/config/podkop-opkg etc/config/sing-box-opkg etc/sing-box/config.json-opkg \
      etc/podkop-mini usr/bin/podkop usr/lib/podkop etc/init.d/podkop \
      usr/libexec/rpcd/podkop.subscription usr/libexec/rpcd/podkop.subscription-dashboard \
      usr/share/rpcd/acl.d/podkop-subscriptions.json usr/share/rpcd/acl.d/podkop-subscription-dashboard.json \
      etc/crontabs/root www/luci-static/resources/view/podkop; do
        if [ -e "/$path" ]; then printf '%s\n' "$path"; fi
    done >"$list"
    : >"$work/missing"
    for path in usr/libexec/rpcd/podkop.subscription usr/libexec/rpcd/podkop.subscription-dashboard \
      etc/config/podkop-opkg etc/config/sing-box-opkg etc/sing-box/config.json-opkg \
      usr/share/rpcd/acl.d/podkop-subscriptions.json usr/share/rpcd/acl.d/podkop-subscription-dashboard.json etc/crontabs/root \
      www/luci-static/resources/view/podkop/subscriptions.js www/luci-static/resources/view/podkop/dashboard-subscription.js \
      etc/podkop-mini/schedule \
      etc/podkop-mini/health.jq etc/podkop-mini/merge.uc etc/podkop-mini/dashboard-control etc/podkop-mini/version; do
        if [ ! -e "/$path" ]; then echo "$path" >>"$work/missing"; fi
    done
    tar -czf "$backup" -C / -T "$list"
}
if [ "$#" -gt 0 ]; then
    if [ "${luci_version#v}" != 0.7.24-r1 ]; then save_package luci-app-podkop; fi
    if [ -z "$(installed luci-i18n-podkop-ru)" ]; then save_package luci-i18n-podkop-ru; fi
    if [ "${podkop_version#v}" != 0.7.24-r1 ]; then save_package podkop; fi
    if [ -z "$engine_version" ]; then
        save_package podkop-engine
        for old in sing-box sing-box-tiny; do
            if [ -n "$(installed "$old")" ]; then save_package "$old"; fi
        done
    fi
fi
[ -z "$(uci changes podkop 2>/dev/null)" ] || fail "Есть несохранённые изменения"
set_backup
tar -tzf "$backup" >/dev/null
backup_ready=1
remaining=$(df -Pk /etc | awk 'END{print $4}')
[ "$remaining" -ge 4096 ] || fail "Недостаточно места после создания копии"
say "Закрытая резервная копия: $backup"
required=8192
if [ "$pm" = opkg ]; then
    for package in "$@"; do required=$((required+$(package_kib "$package"))); done
fi
package_required=$required
if [ "$pm" = opkg ]; then
    credit=$(provider_credit)
    required=$((required-credit))
    [ "$required" -ge 8192 ] || required=8192
    remaining=$(disk_free)
    say "Место: свободно $remaining КиБ; нужно $required КиБ с резервом 8192 КиБ; освобождается $credit КиБ."
    [ "$remaining" -ge "$required" ] || fail "Недостаточно места для проверенных пакетов. Podkop продолжает работать."
    check_tmp 16384
fi
running=0
podkop_running() {
    local state
    state=$(ubus -t 5 call service list '{"name":"sing-box"}' 2>/dev/null) || return 1
    [ -n "$state" ] || return 1
    printf '%s\n' "$state" | jq -e '."sing-box".instances // {} | any(.running == true)' >/dev/null 2>&1 &&
        nft list table inet PodkopTable >/dev/null 2>&1
}
if podkop_running; then running=1; fi
autostart=0
if [ -x /etc/init.d/podkop ] && /etc/init.d/podkop enabled; then autostart=1; fi

cron_enabled=0; cron_running=0
if /etc/init.d/cron enabled; then cron_enabled=1; fi
if pidof crond >/dev/null; then cron_running=1; fi
if [ "$#" -gt 0 ]; then
    "$pm" update
fi
command -v flock >/dev/null || fail "Отсутствует flock для планировщика"

armed=1
if [ "$running" = 1 ]; then /etc/init.d/podkop stop; fi
packages=1
if [ "$#" -gt 0 ]; then
    if [ "$pm" = apk ]; then
        apk add --allow-untrusted "$@" || fail "Пакеты не установились. Резервная копия: $backup"
    else
        # opkg requires explicit removal of the conflicting provider.
        if [ -z "$engine_version" ]; then
            for old in sing-box sing-box-tiny; do
                if [ -n "$(installed "$old")" ]; then
                    opkg remove --force-depends "$old"
                fi
            done
        fi
        # Recheck real free space after removal, including compressed overlays
        # and executables still held open. The estimate never replaces this check.
        [ "$(disk_free)" -ge "$package_required" ] || fail "Недостаточно места для установки IPK после удаления прежнего движка"
        opkg install "$@" || fail "Пакеты не установились. Резервная копия: $backup"
    fi
fi
[ -x /etc/init.d/podkop ] || fail "Podkop не установлен"
sing-box version | grep -q '1.14.10-pdk-r34' || fail "Движок не активен"
# Package postinst may have started a procd job which is still generating JSON
# and has no sing-box PID yet. Stop that job as well before patching its files.
/etc/init.d/podkop stop
for tool in jq curl dig ucode base64; do command -v "$tool" >/dev/null || fail "Нужна утилита $tool"; done
sh setup-addon.sh 9>&-
restore_enabled
if [ "$running" = 1 ]; then /etc/init.d/podkop start; health || fail "Podkop не запустился"; fi
armed=0
say "Установлено. LuCI → Службы → Podkop. Обновите страницу через Ctrl+F5."
