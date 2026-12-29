#!/bin/bash
# =====================================================================
#  КриптоПро CSP + ЭЦП Browser plug-in + Единый клиент JaCarta + автосертификаты
#  Astra Linux SE 1.7 / 1.8 (x86-64)
#
#  Запуск:  bash crypto.sh          — меню
#           bash crypto.sh --now    — установить всё без вопросов
#           bash crypto.sh --jacarta — только JaCarta, без КриптоПро
#           bash crypto.sh --certs  — только цепочка Минцифры / ИИТ 2026
#
#  Положите рядом, в папку crypto/ (одно и то же для всех ПК):
#    linux-amd64_deb.tgz             — КриптоПро CSP (cryptopro.ru, нужна регистрация)
#    JaCarta: оригинальный архив 3.3.6.3921 (автозагрузка при отсутствии)
#    cades-linux-amd64.tar.gz        — плагин (необязательно: попробую скачать сам)
#    license.txt                     — серийный номер КриптоПро (необязательно)
#    root_certs/                     — корневые/промежуточные сертификаты УЦ (.cer/.crt/.p7b)
#    zps_keys/                       — ключи для ЗПС от КриптоПро/Аладдин (если ЗПС включена)
#
#  Как устроена подпись «только с токеном»:
#    сертификат ставится в хранилище пользователя СО ССЫЛКОЙ на ключ на токене.
#    Сам закрытый ключ остаётся на токене. Вынули токен — подписать нечем.
#    Дополнительно при извлечении токена его сертификаты убираются из хранилища,
#    а при вставке — ставятся снова (для всех пользователей ПК, автоматически).
# =====================================================================

SELF="$(readlink -f "$0")"
HERE="$(dirname "$SELF")"
DIST="$HERE/crypto"
CSP_BIN="/opt/cprocsp/bin/amd64"
CSP_SBIN="/opt/cprocsp/sbin/amd64"
WATCH="/usr/local/bin/token-cert-watch"
UNIT="/etc/systemd/user/token-cert-watch.service"
XDG="/etc/xdg/autostart/token-cert-watch.desktop"
PLUGIN_URL="https://www.cryptopro.ru/products/cades/plugin/get_2_0/cades-linux-amd64.tar.gz"
# USB Vendor ID: 24dc — Аладдин (JaCarta, eToken); 0a89 — Актив (Рутокен)
TOKEN_VENDORS="24dc 0a89"

# --- терминал / права ---
if [ ! -t 0 ] && [ -n "$DISPLAY" ] && [ -z "$CRYPTO_IN_TERM" ]; then
    export CRYPTO_IN_TERM=1
    for t in fly-term x-terminal-emulator xterm; do command -v "$t" >/dev/null 2>&1 && exec "$t" -e bash "$SELF" "$@"; done
fi
if [ "$(id -u)" -ne 0 ]; then
    echo "Нужны права администратора. Введите свой пароль:"
    exec sudo env DISPLAY="$DISPLAY" XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}" CRYPTO_IN_TERM=1 bash "$SELF" "$@"
fi

G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; C=$'\e[36m'; N=$'\e[0m'
ok()   { echo "  ${G}[OK]${N} $*"; }
warn() { echo "  ${Y}[!]${N}  $*"; }
err()  { echo "  ${R}[X]${N}  $*"; }
step() { echo; echo "${C}== $*${N}"; }

if [ -n "$DISPLAY" ] && command -v zenity >/dev/null 2>&1; then UI=zenity
elif command -v whiptail >/dev/null 2>&1; then UI=whiptail; else UI=text; fi
TITLE="КриптоПро и токены"
ui_msg()   { set -- "$(printf '%b' "$1")"; [ -n "$NOASK" ] && { echo "$1"; return; }
             case $UI in zenity) zenity --info --title "$TITLE" --text "$1" --width 480 2>/dev/null ;;
                         whiptail) whiptail --title "$TITLE" --msgbox "$1" 20 78 ;;
                         *) echo; echo "$1"; read -r -p "Enter — продолжить " _ ;; esac; }
ui_yesno() { set -- "$(printf '%b' "$1")"; [ -n "$NOASK" ] && return 0
             case $UI in zenity) zenity --question --title "$TITLE" --text "$1" --width 480 2>/dev/null ;;
                         whiptail) whiptail --title "$TITLE" --yesno "$1" 18 78 ;;
                         *) local a; read -r -p "$1 [д/н] " a; [[ "$a" =~ ^[dDдДyY] ]] ;; esac; }
ui_input() { case $UI in zenity) zenity --entry --title "$TITLE" --text "$(printf '%b' "$1")" --entry-text "$2" --width 520 2>/dev/null ;;
                         whiptail) whiptail --title "$TITLE" --inputbox "$(printf '%b' "$1")" 14 78 "$2" 3>&1 1>&2 2>&3 ;;
                         *) local a; printf '%b\n' "$1" >&2; read -r -p "> " a; echo "$a" ;; esac; }
ui_menu()  { local text; text="$(printf '%b' "$1")"; shift
             case $UI in
               zenity) zenity --list --title "$TITLE" --text "$text" --column "Действие" "$@" --width 600 --height 440 --hide-header 2>/dev/null | head -1 ;;
               whiptail) local a=() i=1 it; for it in "$@"; do a+=("$i" "$it"); i=$((i+1)); done
                         local n; n=$(whiptail --title "$TITLE" --menu "$text" 22 84 10 "${a[@]}" 3>&1 1>&2 2>&3) || return 1
                         local all=("$@"); echo "${all[$((n-1))]}" ;;
               *) echo >&2; echo "$text" >&2; local i=1 it; for it in "$@"; do echo "  $i) $it" >&2; i=$((i+1)); done
                  local n; read -r -p "Номер: " n; local all=("$@")
                  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le $# ] && echo "${all[$((n-1))]}" ;;
             esac; }

WORK="$(mktemp -d /tmp/crypto-setup.XXXXXX)" || exit 1
LOG="$(mktemp /var/log/setnet-crypto.XXXXXX.log)" || exit 1
chmod 600 "$LOG"
log_run() { "$@" 2>&1 | tee -a "$LOG"; return "${PIPESTATUS[0]}"; }
# Старые версии APT в Astra 1.7 не всегда поддерживают DPkg::Lock::Timeout.
# Повторяем только при занятой блокировке. Файлы блокировки не удаляем,
# чужие процессы не останавливаем. Общий предел ожидания: 5 минут.
package_retry() {
    local attempt=1 max_attempts=61 pause=5 rc tmp="$WORK/pkg-last.log"
    while :; do
        env LC_ALL=C DEBIAN_FRONTEND=noninteractive "$@" 2>&1 | tee "$tmp" | tee -a "$LOG"
        rc=${PIPESTATUS[0]}
        [ "$rc" -eq 0 ] && return 0
        if ! grep -qiE 'Could not get lock|Unable to acquire (the )?(dpkg frontend )?lock|Unable to lock (the administration directory|directory)|Could not lock|Failed to lock|lock is locked by another process|database is locked by another process|locked by another process' "$tmp"; then
            return "$rc"
        fi
        # Нет смысла ждать при ошибке прав доступа или файловой системы.
        if grep -qiE 'Permission denied|Read-only file system|No space left on device' "$tmp"; then return "$rc"; fi
        if [ "$attempt" -ge "$max_attempts" ]; then
            err "Менеджер пакетов занят более 5 минут. Закройте менеджер пакетов или дождитесь завершения обновления."
            if command -v fuser >/dev/null 2>&1; then
                log_run fuser -v /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock || true
            fi
            return 75
        fi
        if [ "$attempt" -eq 1 ] || [ $((attempt % 6)) -eq 0 ]; then
            warn "Менеджер пакетов занят. Жду освобождения блокировки: $(((attempt-1)*pause)) / 300 сек."
        fi
        sleep "$pause" || return 1
        attempt=$((attempt+1))
    done
}
# APT в Astra Linux 1.7/1.8 может потребовать завершить прерванную настройку dpkg.
# Только при точном сообщении о прерванном dpkg завершаем его штатной командой.
# Однократная попытка за запуск; никакого принудительного удаления пакетов.
DPKG_RECOVERY_ATTEMPTED=0
apt_retry() {
    local rc=0
    package_retry apt-get "$@" || rc=$?
    [ "$rc" -ne 0 ] || return 0
    [ "$rc" -ne 75 ] || return 75
    if ! grep -qiE 'dpkg was interrupted' "$WORK/pkg-last.log"; then return "$rc"; fi
    if [ "$DPKG_RECOVERY_ATTEMPTED" -ne 0 ]; then
        err "dpkg всё ещё требует завершения настройки. Проверьте журнал: $LOG"; return 70
    fi
    DPKG_RECOVERY_ATTEMPTED=1
    warn "Обнаружена прерванная установка пакетов. Завершаю настройку dpkg; не закрывайте терминал."
    package_retry dpkg --configure -a || {
        err "Не удалось завершить настройку dpkg. Проверьте ошибки выше и журнал: $LOG"
        return 70
    }
    ok "Настройка dpkg завершена. Повторяю исходную команду APT."
    rc=0
    package_retry apt-get "$@" || rc=$?
    if [ "$rc" -ne 0 ] && grep -qiE 'dpkg was interrupted' "$WORK/pkg-last.log"; then
        err "dpkg снова сообщает о прерванной установке. Автоматическое восстановление остановлено."
        return 70
    fi
    return "$rc"
}
pkg_installed() { [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]; }
trap 'rm -rf "$WORK"' EXIT

zps_enabled() { grep -qsE '^[[:space:]]*DIGSIG_ELF_MODE[[:space:]]*=[[:space:]]*1' /etc/digsig/digsig_initramfs.conf; }
csp_installed() { [ -x "$CSP_BIN/csptestf" ]; }

# ======================= 0. Проверки =======================
preflight() {
    step "Проверка системы"
    local v; v="$(cat /etc/astra_version 2>/dev/null)"
    ok "Astra Linux: ${v:-не определена}"
    [ "$(dpkg --print-architecture)" = amd64 ] || { err "Нужен x86-64 (amd64)"; return 1; }
    case "$v" in 1.7*|1.8*) ;; *) err "Поддерживаются Astra Linux SE 1.7 и 1.8"; return 1 ;; esac
    if zps_enabled; then warn "ЗПС включена; отключать защиту не будем"; else ok "ЗПС выключена"; fi
    echo "Журнал установки: $LOG"
}

# ======================= 1. Пакеты Astra =======================
pcsc_ready() {
    if systemctl is-active --quiet pcscd.socket || systemctl is-active --quiet pcscd.service; then ok "PC/SC работает"; return 0; fi
    log_run systemctl enable --now pcscd.socket || log_run systemctl enable --now pcscd.service || return 1
    systemctl is-active --quiet pcscd.socket || systemctl is-active --quiet pcscd.service || return 1
    ok "PC/SC работает"
}
install_os_packages() {
    step "Проверка репозиториев и пакетов Astra"
    local pk missing=()
    local rc=0
    apt_retry -o Acquire::Retries=2 update || rc=$?
    if [ "$rc" -eq 75 ] || [ "$rc" -eq 70 ]; then return "$rc"; fi
    [ "$rc" -eq 0 ] || warn "Обновление индексов не удалось; попробуем использовать доступные локальные индексы."
    apt_retry check || { err "База пакетов требует восстановления. Журнал: $LOG"; return 1; }
    for pk in libccid pcscd libpcsclite1 ${1:-}; do pkg_installed "$pk" || missing+=("$pk"); done
    if [ "${#missing[@]}" -gt 0 ]; then
        apt_retry --no-remove -y install "${missing[@]}" || return 1
    fi
    pcsc_ready
}

# ======================= 2. КриптоПро CSP =======================
# Ровно те галочки, что в графическом установщике КриптоПро (install_gui.sh):
#   [x] Криптопровайдер KC1            -> install.sh kc1
#   [ ] Провайдер KC2                  -> НЕ ставим
#   [x] Графический интерфейс           -> cprocsp-rdr-gui-gtk
#   [x] Инструменты КриптоПро (cptools) -> cprocsp-cptools-gtk
#   [x] Поддержка смарт-карт и токенов  -> весь набор считывателей ниже (вкл. JaCarta, Рутокен, PC/SC)
#   [x] Библиотека PKCS #11             -> lsb-cprocsp-pkcs11
#   [x] Браузерный плагин + CAdES       -> cprocsp-pki-cades cprocsp-pki-plugin
CSP_READERS="cprocsp-rdr-pcsc cprocsp-rdr-emv cprocsp-rdr-inpaspot cprocsp-rdr-kst cprocsp-rdr-mskey \
cprocsp-rdr-novacard cprocsp-rdr-edoc cprocsp-rdr-rutoken cprocsp-rdr-jacarta cprocsp-rdr-cloud \
cprocsp-rdr-cpfkc cprocsp-rdr-infocrypt cprocsp-rdr-rosan cprocsp-rdr-cryptoki cprocsp-rdr-rustoken"
CSP_EXTRA="cprocsp-rdr-gui-gtk cprocsp-cptools-gtk $CSP_READERS lsb-cprocsp-pkcs11 cprocsp-pki-cades cprocsp-pki-plugin"

csp_version() { dpkg-query -W -f='${Version}' lsb-cprocsp-base 2>/dev/null; }

# КриптоПро уже стоит: доставить только недостающие компоненты из архива (если он есть)
csp_add_missing() {
    local tgz d pk f debs=()
    tgz="$(ls -1 "$DIST"/linux-amd64_deb*.tgz "$HERE"/linux-amd64_deb*.tgz 2>/dev/null | head -1)"
    [ -n "$tgz" ] || { ok "Архива нет — компоненты не доустанавливаю"; return 0; }
    tar -xzf "$tgz" -C "$WORK" 2>/dev/null || return 0
    d="$(find "$WORK" -maxdepth 2 -type f -name install.sh -path '*linux-amd64_deb*' -printf '%h\n' | head -1)"
    [ -n "$d" ] || return 0
    for pk in $CSP_EXTRA; do
        if pkg_installed "$pk-64" || pkg_installed "$pk"; then continue; fi
        f="$(ls -1 "$d"/"$pk"-64_*.deb "$d"/"$pk"_*.deb 2>/dev/null | head -1)"
        [ -n "$f" ] && debs+=("$f")
    done
    if [ ${#debs[@]} -eq 0 ]; then ok "Все нужные компоненты КриптоПро уже стоят"; return 0; fi
    local installed_version archive_version base
    base="$(find "$d" -maxdepth 1 -name 'lsb-cprocsp-base_*.deb' -print -quit)"
    installed_version="$(csp_version)"; archive_version="$(dpkg-deb -f "$base" Version 2>/dev/null)"
    if [ "$installed_version" != "$archive_version" ]; then
        warn "Версии КриптоПро различаются ($installed_version / $archive_version); недостающие компоненты требуют архива установленной версии."
        return 1
    fi
    apt_retry --no-remove -y install "${debs[@]}" || return 1
    ok "Доустановлено компонентов: ${#debs[@]} ($(printf '%s\n' "${debs[@]}" | xargs -n1 basename | sed 's/_.*//' | tr '\n' ' '))"
}

install_csp() {
    step "КриптоПро CSP"
    if csp_installed; then
        ok "Уже установлен (версия $(csp_version)) — переустанавливать не буду"
        csp_add_missing
        return $?
    fi
    local tgz; tgz="$(ls -1 "$DIST"/linux-amd64_deb*.tgz "$HERE"/linux-amd64_deb*.tgz 2>/dev/null | head -1)"
    if [ -z "$tgz" ]; then
        if csp_installed; then ok "Уже установлен"; return 0; fi
        err "Нет архива КриптоПро CSP (linux-amd64_deb.tgz) в $DIST/"
        warn "Скачайте «КриптоПро CSP 5.0 для Linux (x64, deb)»: https://www.cryptopro.ru/products/csp/downloads"
        return 1
    fi
    tar -xzf "$tgz" -C "$WORK" || { err "Архив повреждён"; return 1; }
    local d; d="$(find "$WORK" -maxdepth 2 -type f -name install.sh -path '*linux-amd64_deb*' -printf '%h\n' | head -1)"
    [ -n "$d" ] || { err "В архиве нет install.sh"; return 1; }
    ok "Архив: $(basename "$tgz"), версия $(sed -n 's/^version=//p' "$d/linux-amd64.ini" 2>/dev/null)"

    # ЗПС: ключ КриптоПро для Astra есть прямо в архиве
    if zps_enabled; then
        local k; k="$(ls -1 "$d"/cprocsp-astra-digsig-key_*.deb 2>/dev/null | head -1)"
        if [ -n "$k" ]; then
            apt_retry --no-remove -y install "$k" \
                && { ok "Ключ ЗПС КриптоПро установлен"; update-initramfs -uk all >/dev/null 2>&1; NEED_REBOOT=1; } \
                || warn "Ключ ЗПС КриптоПро не установился (см. журнал)"
        fi
    fi

    # ставим только те доп. пакеты, что есть в архиве
    local pk list=""
    for pk in $CSP_EXTRA; do
        if compgen -G "$d/$pk-64_*.deb" >/dev/null || compgen -G "$d/${pk}_*.deb" >/dev/null; then list="$list $pk"; fi
    done
    ( cd "$d" && log_run ./install.sh --yes kc1 $list ) || return 1
    if ! csp_installed; then
        err "КриптоПро не установился. Последние строки журнала:"; tail -15 "$LOG" | sed 's/^/      /'
        return 1
    fi
    ok "КриптоПро CSP: KC1 (без KC2) + поддержка смарт-карт и токенов + PKCS#11 + графика"
    # Статус browser plug-in проверяется отдельно.
    apt_retry check || return 1
}

# ---- лицензия: из license.txt или окошком ----
license_view() { "$CSP_SBIN"/cpconfig -license -view 2>/dev/null; }
license_set() {  # $1 = ключ
    local key; key="$(echo "$1" | tr -d ' \r\n' | tr 'a-z' 'A-Z')"
    [ -n "$key" ] || return 1
    if "$CSP_SBIN"/cpconfig -license -set "$key" >/dev/null 2>&1; then
        ok "Лицензия КриптоПро введена"
        :
        return 0
    fi
    err "КриптоПро не принял ключ"
    return 1
}
license_ask() {
    csp_installed || { err "Сначала нужен КриптоПро CSP"; return 1; }
    step "Лицензия КриптоПро"
    if [ -z "$LIC_MANUAL" ] && [ -s "$DIST/license.txt" ]; then
        license_set "$(head -1 "$DIST/license.txt")" && return 0
    fi
    local cur; cur="$(license_view | head -4)"
    if [ -z "$LIC_MANUAL" ] && [ -n "$cur" ] && ! echo "$cur" | grep -qiE 'trial|пробн|expired|истек|demo'; then
        ok "Лицензия уже введена"
        return 0
    fi
    [ -n "$NOASK" ] && return 1
    local key tries=0
    while [ $tries -lt 3 ]; do
        key="$(ui_input "Введите серийный номер лицензии КриптоПро CSP\n(вида 5050X-XXXXX-XXXXX-XXXXX-XXXXX).\n\nСейчас:\n$cur\n\nОставьте пустым — будет пробный период 90 дней." "")" || key=""
        [ -z "$key" ] && { warn "Лицензия не введена — работает пробный период"; return 0; }
        if license_set "$key"; then
            if ui_yesno "Ключ принят.\n\nСохранить его на флешке (crypto/license.txt),\nчтобы на других ПК он подставлялся сам?\n\n(Только если ваша лицензия рассчитана на несколько ПК.)"; then
                [ -n "$NOASK" ] || { echo "$key" > "$DIST/license.txt"; ok "Сохранён в crypto/license.txt"; }
            fi
            return 0
        fi
        tries=$((tries+1))
        ui_msg "КриптоПро не принял этот номер. Проверьте и введите ещё раз."
    done
}

# ======================= 3. Плагин КриптоПро ЭЦП Browser plug-in =======================
install_plugin() {
    step "КриптоПро ЭЦП Browser plug-in"
    if pkg_installed cprocsp-pki-plugin-64 || pkg_installed cprocsp-pki-plugin; then ok "Уже установлен"; return 0; fi
    local arc; arc="$(ls -1 "$DIST"/cades*linux*amd64*.tar.gz 2>/dev/null | head -1)"
    if [ -z "$arc" ]; then
        arc="$WORK/cades-linux-amd64.tar.gz"
        if curl -fsSL --max-time 120 -o "$arc" "$PLUGIN_URL" 2>/dev/null || wget -q -T 120 -O "$arc" "$PLUGIN_URL" 2>/dev/null; then
            ok "Скачан с cryptopro.ru"
        else
            warn "Скачать не удалось — положите cades-linux-amd64.tar.gz в $DIST/ (https://www.cryptopro.ru/products/cades/plugin)"
            return 1
        fi
    fi
    mkdir -p "$WORK/cades" && tar -xzf "$arc" -C "$WORK/cades" 2>/dev/null || { warn "Архив плагина не распаковался"; return 1; }
    local debs=(); while IFS= read -r f; do debs+=("$f"); done < <(find "$WORK/cades" -name 'cprocsp-pki-*amd64*.deb' | grep -vi phpcades | sort)
    [ ${#debs[@]} -gt 0 ] || { warn "В архиве плагина нет пакетов deb"; return 1; }
    apt_retry --no-remove -y install "${debs[@]}" || return 1
    if ! pkg_installed cprocsp-pki-plugin-64 && ! pkg_installed cprocsp-pki-plugin; then err "Плагин не установлен"; return 1; fi
    ok "Плагин установлен (в браузере включите расширение «CryptoPro Extension for CAdES Browser Plug-in»)"
}

# ======================= 4. Единый клиент JaCarta =======================
JC_ARCHIVE=jacartauc_3.3.6.3921_al_x64.tgz
JC_URL="https://aladdin-rd.ru/upload/downloads/JaCarta_UC/jacarta-3.3.6/lunix/distributions/$JC_ARCHIVE"
JC_SHA=7fb0e5aec89515132e667c8d76c22ad1060671fe5c2d337090e212d5bfd8db30
JC_FILES=(jcpkcs11-2_2.11.4.1231_al_x64.deb jacartauc_3.3.6.3921_al_x64.deb jcsecurbio_1.1.2.252_x64.deb AO_Aladdin_public.key)
JC_HASHES=(fd7e9eeeb3b6252fe4ba624b9d5112de869748394bc5c43ef2a9379a16ea6ac6 ba678c38989ec7d669b778327163865259cfc43882b0f25c4f594e5f11a42915 a6c751ca4253bc1d921ec21f5465f6522b40f7e9ca9c15adeb37a67e8faad93c c8c8b258ad779f808dce8788c81ba7941ccd9fd0dfefa9f9388e3042662673ad)

sha_ok() { [ -f "$2" ] && printf '%s  %s\n' "$1" "$2" | sha256sum -c --status; }
jc_installed() { pkg_installed jcpkcs11-2 && pkg_installed jacartauc && pkg_installed jcsecurbio; }

jc_unpack() {
    local a="$1" d="$2" i
    sha_ok "$JC_SHA" "$a" || return 1
    # Извлекаем только известные файлы проверенного архива.
    tar -xzf "$a" -C "$d" -- "${JC_FILES[@]}" || return 1
    for i in "${!JC_FILES[@]}"; do sha_ok "${JC_HASHES[i]}" "$d/${JC_FILES[i]}" || return 1; done
}

jc_prepare() {
    local d="$WORK/jc" a i f valid=1
    mkdir -p "$d" || return 1
    # Офлайн: распакованные файлы этой проверенной версии.
    for i in "${!JC_FILES[@]}"; do
        f="$(find "$DIST" -type f -name "${JC_FILES[i]}" -print -quit)"
        if [ -n "$f" ] && sha_ok "${JC_HASHES[i]}" "$f"; then cp -- "$f" "$d/${JC_FILES[i]}" || return 1; else valid=0; fi
    done
    [ "$valid" = 1 ] && { ok "Проверены локальные пакеты JaCarta"; return 0; }
    # Офлайн: оригинальный архив, в том числе в подпапке.
    while IFS= read -r -d '' a; do
        if jc_unpack "$a" "$d"; then ok "Проверен локальный архив: $(basename "$a")"; return 0; fi
        warn "Контрольная сумма локального архива не совпадает; использовать его нельзя"
    done < <(find "$DIST" -type f -name "$JC_ARCHIVE" -print0)
    step "Скачивание JaCarta с сайта Аладдин"
    a="$WORK/$JC_ARCHIVE"
    if command -v curl >/dev/null 2>&1; then
        log_run curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 15 --max-time 180 --output "$a" "$JC_URL" || { err "Не удалось скачать JaCarta"; return 1; }
    elif command -v wget >/dev/null 2>&1; then
        log_run wget --https-only --timeout=30 --tries=3 -O "$a" "$JC_URL" || { err "Не удалось скачать JaCarta"; return 1; }
    else
        err "Не найден curl или wget; положите $JC_ARCHIVE в $DIST"; return 1
    fi
    jc_unpack "$a" "$d" || { err "Архив не прошёл проверку SHA-256"; return 1; }
    ok "Скачан и проверен оригинальный дистрибутив"
    # Кэш для повторного запуска (не обязательный для установки).
    if [ ! -e "$DIST/$JC_ARCHIVE" ]; then cp -n -- "$a" "$DIST/$JC_ARCHIVE" || warn "Не удалось сохранить архив в $DIST"; fi
}

jc_zps() {
    local key=/etc/digsig/keys/AO_Aladdin_public.key source="$WORK/jc/AO_Aladdin_public.key"
    zps_enabled || return 0
    if [ -e "$key" ] && ! cmp -s "$key" "$source"; then
        err "Установлен другой публичный ключ Аладдин; необходима проверка администратором."; return 1
    fi
    if [ ! -e "$key" ] || [ -e /run/setnet-jacarta-initramfs-pending ]; then
        mkdir -p /etc/digsig/keys || return 1
        install -m 0644 "$source" "$key" || return 1
        touch /run/setnet-jacarta-initramfs-pending || return 1
        log_run update-initramfs -u -k all || return 1
        touch /run/setnet-jacarta-reboot-required || return 1
        rm -f /run/setnet-jacarta-initramfs-pending
    fi
    if [ -e /run/setnet-jacarta-reboot-required ]; then
        warn "Ключ ЗПС подготовлен. Перезагрузите компьютер и запустите установщик снова."
        return 75
    fi
}

install_jacarta() {
    step "Единый клиент JaCarta (Astra Linux amd64)"
    if jc_installed; then pcsc_ready || return 1; ok "Все три компонента JaCarta уже установлены"; return 0; fi
    jc_prepare || { err "Нет проверенного дистрибутива. Офлайн: $DIST/$JC_ARCHIVE"; return 1; }
    jc_zps || return $?
    local d="$WORK/jc" pk f current target deps=(pcscd libccid libpcsclite1 gcr libpcre16-3 libxcb-xinerama0) debs=() missing=()
    for pk in "${deps[@]}"; do pkg_installed "$pk" || missing+=("$pk"); done
    if [ "${#missing[@]}" -gt 0 ]; then warn "Не хватает зависимостей: ${missing[*]}"; fi
    for f in "$d"/*.deb; do
        pk=$(dpkg-deb -f "$f" Package) || return 1
        target=$(dpkg-deb -f "$f" Version) || return 1
        current=$(dpkg-query -W -f='${Version}' "$pk" 2>/dev/null) || current=""
        if [ -n "$current" ] && dpkg --compare-versions "$current" gt "$target"; then
            if pkg_installed "$pk"; then warn "$pk: более новая версия уже установлена"; continue; fi
            err "$pk: неполная установка более новой версии; автоматическое понижение запрещено"; return 1
        fi
        debs+=("$f")
    done
    # Не удаляем другие пакеты и не отключаем проверки безопасности APT.
    apt_retry --no-remove -y install "${missing[@]}" "${debs[@]}" || {
        err "APT не смог установить JaCarta. Причина выше; журнал: $LOG"; return 1;
    }
    local failed=0
    for pk in jcpkcs11-2 jacartauc jcsecurbio; do
        if pkg_installed "$pk"; then ok "$pk $(dpkg-query -W -f='${Version}' "$pk")"; else err "$pk не настроен"; failed=1; fi
    done
    [ "$failed" = 0 ] || return 1
    pcsc_ready || { err "Не удалось запустить PC/SC, проверьте журнал: $LOG"; return 1; }
    ok "JaCarta установлен. Подключите токен и проверьте его в Едином клиенте."
}

# ======================= Сертификаты Минцифры / АО ИИТ (К3) 2026 =======================
# Оригинальные публичные сертификаты из официальных источников (не закрытые ключи).
# https://www.nalog.gov.ru/rn77/related_activities/ucfns/ccenter_res/
# http://crl.gosuslugi.ru/cdp/guc2026.crt — серийный номер 18C34DF536B9FDE22979E55C48083650
# https://iitrust.ru/el-podpis/kornevoy-sos
# https://uc1.iitrust.ru/uc/CA-IIT-%28K3%29-2026.cer
cert_store_has() {
    local store="$1" thumb="$2" result
    result="$("$CSP_BIN/certmgr" -list -store "$store" -thumbprint "$thumb" 2>&1)" || {
        printf '%s\n' "$result" >> "$LOG"; return 1;
    }
    printf '%s\n' "$result" >> "$LOG"
    printf '%s\n' "$result" | grep -i 'SHA1' | tr -d '[:space:]:' | grep -qiF "$thumb"
}
cert_install_checked() {
    local store="$1" thumb="$2" file="$3" description="$4"
    if cert_store_has "$store" "$thumb"; then ok "$description уже установлен ($store)"; return 0; fi
    step "Установка: $description ($store)"
    # -all относится только к одному точно проверенному DER-файлу.
    log_run "$CSP_BIN/certmgr" -inst -all -store "$store" -file "$file" || {
        err "Не удалось установить $description. Журнал: $LOG"; return 1;
    }
    if ! cert_store_has "$store" "$thumb"; then
        err "$description не обнаружен в $store после установки. Журнал: $LOG"; return 1
    fi
    ok "$description установлен и проверен ($store)"
}
install_iit_chain() {
    step "Цепочка доверия ЭП: Минцифры / ИИТ (2026)"
    [ -x "$CSP_BIN/certmgr" ] || { err "Не найден certmgr. Сначала установите КриптоПро CSP."; return 1; }
    local d="$WORK/iit-2026" root ca
    mkdir -p "$d" || return 1
    root="$d/mincifry-2026.cer"; ca="$d/iit-k3-2026.cer"
    base64 -d > "$root" <<'SETNET_ROOT_DER'
MIIF6zCCBZigAwIBAgIQGMNN9Ta5/eIpeeVcSAg2UDAKBggqhQMHAQEDAjCCATsxITAfBgkqhkiG
9w0BCQEWEmRpdEBkaWdpdGFsLmdvdi5ydTELMAkGA1UEBhMCUlUxGDAWBgNVBAgMDzc3INCc0L7R
gdC60LLQsDEZMBcGA1UEBwwQ0LMuINCc0L7RgdC60LLQsDFTMFEGA1UECQxK0J/RgNC10YHQvdC1
0L3RgdC60LDRjyDQvdCw0LHQtdGA0LXQttC90LDRjywg0LTQvtC8IDEwLCDRgdGC0YDQvtC10L3Q
uNC1IDIxJjAkBgNVBAoMHdCc0LjQvdGG0LjRhNGA0Ysg0KDQvtGB0YHQuNC4MRgwFgYFKoUDZAES
DTEwNDc3MDIwMjY3MDExFTATBgUqhQNkBBIKNzcxMDQ3NDM3NTEmMCQGA1UEAwwd0JzQuNC90YbQ
uNGE0YDRiyDQoNC+0YHRgdC40LgwHhcNMjYwMjAyMDk1NTU0WhcNNDQwMjAyMDk1NTU0WjCCATsx
ITAfBgkqhkiG9w0BCQEWEmRpdEBkaWdpdGFsLmdvdi5ydTELMAkGA1UEBhMCUlUxGDAWBgNVBAgM
Dzc3INCc0L7RgdC60LLQsDEZMBcGA1UEBwwQ0LMuINCc0L7RgdC60LLQsDFTMFEGA1UECQxK0J/R
gNC10YHQvdC10L3RgdC60LDRjyDQvdCw0LHQtdGA0LXQttC90LDRjywg0LTQvtC8IDEwLCDRgdGC
0YDQvtC10L3QuNC1IDIxJjAkBgNVBAoMHdCc0LjQvdGG0LjRhNGA0Ysg0KDQvtGB0YHQuNC4MRgw
FgYFKoUDZAESDTEwNDc3MDIwMjY3MDExFTATBgUqhQNkBBIKNzcxMDQ3NDM3NTEmMCQGA1UEAwwd
0JzQuNC90YbQuNGE0YDRiyDQoNC+0YHRgdC40LgwZjAfBggqhQMHAQEBATATBgcqhQMCAiMBBggq
hQMHAQECAgNDAARAOlhswj7Pnz34kJ+O81FNUAAxUf7gHbRnAMtoJnMoSyZHVHMlJDYeRar7rWlx
XbOkN0hOUzCXgvDWt02Vbc+JKaOCAmswggJnMIIBLQYFKoUDZHAEggEiMIIBHgxp0J/QkNCa0Jwg
wqvQmtGA0LjQv9GC0L7Qn9GA0L4gSFNNwrsg0LLQtdGA0YHQuNGPIDIuMCAo0LrQvtC80L/Qu9C1
0LrRgtCw0YbQuNGPIDEpKNC40YHQv9C+0LvQvdC10L3QuNC1IDEpDEPQn9CQ0JogwqvQk9C+0LvQ
vtCy0L3QvtC5INGD0LTQvtGB0YLQvtCy0LXRgNGP0Y7RidC40Lkg0YbQtdC90YLRgMK7DDbQl9Cw
0LrQu9GO0YfQtdC90LjQtSDihJYgMTQ5LzMvMi8xLzIxMCDQvtGCIDMxLjAxLjIwMjMMNNCX0LDQ
utC70Y7Rh9C10L3QuNC1IOKEliAxNDkvNy82LzQ0NyDQvtGCIDMwLjA5LjIwMjUwdAYFKoUDZG8E
awxp0J/QkNCa0JwgwqvQmtGA0LjQv9GC0L7Qn9GA0L4gSFNNwrsg0LLQtdGA0YHQuNGPIDIuMCAo
0LrQvtC80L/Qu9C10LrRgtCw0YbQuNGPIDEpKNC40YHQv9C+0LvQvdC10L3QuNC1IDEpMAwGBSqF
A2RyBAMCAQAwQwYDVR0gBDwwOjAIBgYqhQNkcQEwCAYGKoUDZHECMAgGBiqFA2RxAzAIBgYqhQNk
cQQwCAYGKoUDZHEFMAYGBFUdIAAwDgYDVR0PAQH/BAQDAgEGMCsGA1UdEAQkMCKADzIwMjYwMjAy
MDk1NTU0WoEPMjAzNDAyMDIwOTU1NTRaMA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0OBBYEFMFFwA33
zK3KCN8nTOEzuIoh+8tTMAoGCCqFAwcBAQMCA0EA5Ut/qWZRPqet7G/mMKM7rp0P319KF0V09kId
5GT/AClPLy87uaw2s5+nVDcftXlmoAcK5cHYxGeGIoU3lxdN6w==
SETNET_ROOT_DER
    [ "$?" -eq 0 ] || return 1
    base64 -d > "$ca" <<'SETNET_IIT_DER'
MIIIRzCCB/SgAwIBAgIKSMyVvQAAAAAMiTAKBggqhQMHAQEDAjCCATsxITAfBgkqhkiG9w0BCQEW
EmRpdEBkaWdpdGFsLmdvdi5ydTELMAkGA1UEBhMCUlUxGDAWBgNVBAgMDzc3INCc0L7RgdC60LLQ
sDEZMBcGA1UEBwwQ0LMuINCc0L7RgdC60LLQsDFTMFEGA1UECQxK0J/RgNC10YHQvdC10L3RgdC6
0LDRjyDQvdCw0LHQtdGA0LXQttC90LDRjywg0LTQvtC8IDEwLCDRgdGC0YDQvtC10L3QuNC1IDIx
JjAkBgNVBAoMHdCc0LjQvdGG0LjRhNGA0Ysg0KDQvtGB0YHQuNC4MRgwFgYFKoUDZAESDTEwNDc3
MDIwMjY3MDExFTATBgUqhQNkBBIKNzcxMDQ3NDM3NTEmMCQGA1UEAwwd0JzQuNC90YbQuNGE0YDR
iyDQoNC+0YHRgdC40LgwHhcNMjYwOTIyMDkzMjU4WhcNNDEwOTIyMDkzMjU4WjCCAVsxHDAaBgkq
hkiG9w0BCQEWDTc3QGlpdHJ1c3QucnUxTzBNBgNVBAkMRtGD0LsuINCc0LjRiNC40L3QsCwg0LQu
IDU2LCDRgdGC0YAuIDIsINGN0YIuIDIsINC/0L7QvC4gSVgsINC60L7QvC4gMTExCzAJBgNVBAYT
AlJVMRwwGgYDVQQIDBM3NyDQsy4g0JzQvtGB0LrQstCwMRUwEwYDVQQHDAzQnNC+0YHQutCy0LAx
XzBdBgNVBAoMVtCQ0JrQptCY0J7QndCV0KDQndCe0JUg0J7QkdCp0JXQodCi0JLQniAi0JjQndCk
0J7QotCV0JrQoSDQmNCd0KLQldCg0J3QldCiINCi0KDQkNCh0KIiMRgwFgYFKoUDZAESDTEwMjc3
MzkxMTMwNDkxFTATBgUqhQNkBBIKNzc0MzAyMDU2MDEWMBQGA1UEAwwN0JDQniAi0JjQmNCiIjBm
MB8GCCqFAwcBAQEBMBMGByqFAwICIwEGCCqFAwcBAQICA0MABEAD2v17YMOcd3SRu5763jY9wp64
d8uX6yBYm4DyJ+eDhkUPF+7Q81HCdXu/WZjxBENbGRYuEqzl9lMocbmrzQd5o4IErTCCBKkwDgYD
VR0PAQH/BAQDAgEGMBIGA1UdEwEB/wQIMAYBAf8CAQAwgZ8GBSqFA2RvBIGVDIGS0KHRgNC10LTR
gdGC0LLQviDQutGA0LjQv9GC0L7Qs9GA0LDRhNC40YfQtdGB0LrQvtC5INC30LDRidC40YLRiyDQ
uNC90YTQvtGA0LzQsNGG0LjQuCBWaVBOZXQgQ1NQIDQuNCAo0JLQtdGA0YHQuNGPIDQuNC4yKSAo
0LjRgdC/0L7Qu9C90LXQvdC40LUgMykwJwYDVR0gBCAwHjAIBgYqhQNkcQEwCAYGKoUDZHECMAgG
BiqFA2RxAzAdBgNVHQ4EFgQUSGDj+n75GSqV60aqcuDf/G+L29gwKwYDVR0QBCQwIoAPMjAyNjA5
MTQxNzQ5MDBagQ8yMDMxMDkxNDE3NDkwMFowggF8BgNVHSMEggFzMIIBb4AUwUXADffMrcoI3ydM
4TO4iiH7y1OhggFDpIIBPzCCATsxITAfBgkqhkiG9w0BCQEWEmRpdEBkaWdpdGFsLmdvdi5ydTEL
MAkGA1UEBhMCUlUxGDAWBgNVBAgMDzc3INCc0L7RgdC60LLQsDEZMBcGA1UEBwwQ0LMuINCc0L7R
gdC60LLQsDFTMFEGA1UECQxK0J/RgNC10YHQvdC10L3RgdC60LDRjyDQvdCw0LHQtdGA0LXQttC9
0LDRjywg0LTQvtC8IDEwLCDRgdGC0YDQvtC10L3QuNC1IDIxJjAkBgNVBAoMHdCc0LjQvdGG0LjR
hNGA0Ysg0KDQvtGB0YHQuNC4MRgwFgYFKoUDZAESDTEwNDc3MDIwMjY3MDExFTATBgUqhQNkBBIK
NzcxMDQ3NDM3NTEmMCQGA1UEAwwd0JzQuNC90YbQuNGE0YDRiyDQoNC+0YHRgdC40LiCEBjDTfU2
uf3iKXnlXEgINlAwaAYDVR0fBGEwXzAtoCugKYYnaHR0cDovL2NybC5nb3N1c2x1Z2kucnUvY2Rw
L2d1YzIwMjYuY3JsMC6gLKAqhihodHRwOi8vY3JsMi5nb3N1c2x1Z2kucnUvY2RwL2d1YzIwMjYu
Y3JsMEMGCCsGAQUFBwEBBDcwNTAzBggrBgEFBQcwAoYnaHR0cDovL2NybC5nb3N1c2x1Z2kucnUv
Y2RwL2d1YzIwMjYuY3J0MIIBLQYFKoUDZHAEggEiMIIBHgxp0J/QkNCa0JwgwqvQmtGA0LjQv9GC
0L7Qn9GA0L4gSFNNwrsg0LLQtdGA0YHQuNGPIDIuMCAo0LrQvtC80L/Qu9C10LrRgtCw0YbQuNGP
IDEpKNC40YHQv9C+0LvQvdC10L3QuNC1IDEpDEPQn9CQ0JogwqvQk9C+0LvQvtCy0L3QvtC5INGD
0LTQvtGB0YLQvtCy0LXRgNGP0Y7RidC40Lkg0YbQtdC90YLRgMK7DDbQl9Cw0LrQu9GO0YfQtdC9
0LjQtSDihJYgMTQ5LzMvMi8xLzIxMCDQvtGCIDMxLjAxLjIwMjMMNNCX0LDQutC70Y7Rh9C10L3Q
uNC1IOKEliAxNDkvNy82LzQ0NyDQvtGCIDMwLjA5LjIwMjUwDAYFKoUDZHIEAwIBATAKBggqhQMH
AQEDAgNBAIIIm4r0hsLi9UhKX/u1H7ia8WsY6z72E48fvCQeLBJ8w+4Fdo03sxXCdvZdd99C6kaP
id7zk1mdgLg6+kxuglU=
SETNET_IIT_DER
    [ "$?" -eq 0 ] || return 1
    # Проверяем ОБА файла до любых изменений хранилища.
    printf '%s  %s\n%s  %s\n' \
      a2375989f1e52984eb138416012e1d302b44c2026290d45890640c739dd32aa8 "$root" \
      732b69c074d0025a356f02924866daf98fa4867a2162c9cc293944cbbba571b8 "$ca" | sha256sum -c --status || {
        err "Ошибка целостности сертификатов SHA-256. Установка остановлена."; return 1;
    }
    ok "Оба официальных сертификата прошли проверку SHA-256"
    cert_install_checked mRoot 2FDEDE3B528B3DD0CBAD26D1628F40A5AB596F2F "$root" "Головной УЦ Минцифры от 02.02.2026" || return 1
    cert_install_checked mCA D22AED6A8E95B16992AA7A7986B09B56FA2C2BE6 "$ca" "Подчинённый УЦ АО ИИТ (К3) 2026" || return 1
    ok "Цепочка установлена в хранилища компьютера для всех пользователей."
    echo "Перезапустите браузер пользователя и проверьте подпись. Журнал: $LOG"
}

# ======================= 5. Корневые сертификаты УЦ =======================
install_root_certs() {
    [ -d "$DIST/root_certs" ] || return 0
    csp_installed || return 0
    step "Сертификаты удостоверяющих центров (для всех пользователей)"
    local f store n=0
    for f in "$DIST"/root_certs/*; do
        [ -f "$f" ] || continue
        case "${f,,}" in
            *.p7b|*.p7c) "$CSP_BIN"/certmgr -inst -all -store mRoot -file "$f" >/dev/null 2>&1 && n=$((n+1)) ;;
            *.cer|*.crt|*.pem|*.der)
                store=mCA
                if command -v openssl >/dev/null 2>&1; then
                    local s i
                    s="$(openssl x509 -in "$f" -noout -subject 2>/dev/null || openssl x509 -inform der -in "$f" -noout -subject 2>/dev/null)"
                    i="$(openssl x509 -in "$f" -noout -issuer 2>/dev/null || openssl x509 -inform der -in "$f" -noout -issuer 2>/dev/null)"
                    [ -n "$s" ] && [ "${s#subject=}" = "${i#issuer=}" ] && store=mRoot
                fi
                "$CSP_BIN"/certmgr -inst -store "$store" -file "$f" >/dev/null 2>&1 && n=$((n+1)) && ok "$(basename "$f") -> $store" ;;
        esac
    done
    ok "Установлено сертификатов УЦ: $n"
}

# ======================= 6. Автоустановка сертификатов с токена =======================
install_watcher() {
    step "Автоустановка сертификата при вставке токена"
    csp_installed || { err "Сначала нужен КриптоПро CSP"; return 1; }
    cat > "$WATCH" <<EOF
#!/bin/bash
# Следит за токеном: вставили — ставит сертификаты (со ссылкой на ключ на токене),
# вынули — убирает сертификаты этого токена из хранилища пользователя.
CSP="$CSP_BIN"
VENDORS="$TOKEN_VENDORS"
EOF
    cat >> "$WATCH" <<'EOF'
LOCK="${XDG_RUNTIME_DIR:-/tmp}/token-cert-watch-$(id -u).lock"
exec 9>"$LOCK"; flock -n 9 || exit 0          # только один экземпляр на пользователя

present() {
    local v; for v in $VENDORS; do grep -qsx "$v" /sys/bus/usb/devices/*/idVendor && return 0; done; return 1
}
say() {
    command -v notify-send >/dev/null 2>&1 && notify-send -i dialog-password "$1" "$2" 2>/dev/null
    logger -t token-cert "$1: $2"
}
# отпечатки сертификатов в хранилище, ключ которых лежит на токене (не на диске)
token_thumbs() {
    "$CSP"/certmgr -list -store uMy 2>/dev/null | awk '
        /^[0-9]+-+/            { if (t != "" && onToken) print t; t=""; onToken=0 }
        /SHA1 (Hash|Thumbprint)/ { sub(/.*: */, ""); sub(/^0x/, ""); gsub(/ /, ""); t=$0 }
        /^Container/           { c=$0; sub(/.*: */, "", c); if (c !~ /^(HDIMAGE|REGISTRY|\\\\\.\\HDIMAGE|\\\\\.\\REGISTRY)/) onToken=1 }
        END                    { if (t != "" && onToken) print t }'
}
absorb() {
    local i n before after
    before=$(token_thumbs | wc -l)
    for i in 1 2 3 4 5 6; do                # pcscd нужно пару секунд, чтобы увидеть токен
        sleep 2
        "$CSP"/csptestf -absorb -certs -autoprov >/dev/null 2>&1
        after=$(token_thumbs | wc -l)
        [ "$after" -gt 0 ] && break
    done
    if [ "$after" -gt 0 ]; then say "Токен подключён" "Сертификатов: $after. Можно подписывать."
    else say "Токен подключён" "Сертификат на токене не найден"; fi
}
cleanup() {
    local t n=0
    for t in $(token_thumbs); do "$CSP"/certmgr -delete -thumbprint "$t" -store uMy >/dev/null 2>&1 && n=$((n+1)); done
    [ "$n" -gt 0 ] && say "Токен извлечён" "Подписание недоступно, пока токен не вставлен."
}

state=""
while true; do
    if present; then
        [ "$state" != on ] && { absorb; state=on; }
    else
        [ "$state" != off ] && { cleanup; state=off; }
    fi
    sleep 3
done
EOF
    chmod 755 "$WATCH"
    # для всех пользователей: systemd user-сервис + автозапуск сеанса (что сработает — то и запустит; дубли исключены)
    cat > "$UNIT" <<EOF
[Unit]
Description=Автоустановка сертификатов с токена (КриптоПро)
After=graphical-session.target

[Service]
ExecStart=$WATCH
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF
    systemctl --global enable token-cert-watch.service >/dev/null 2>&1
    cat > "$XDG" <<EOF
[Desktop Entry]
Type=Application
Name=Сертификаты с токена
Exec=$WATCH
NoDisplay=true
X-GNOME-Autostart-enabled=true
EOF
    ok "Установлено для всех пользователей этого ПК (заработает со следующего входа в систему)"
    ok "Вставили токен → сертификат ставится сам; вынули → убирается"
    # уже вошедшим пользователям — запустить сразу
    local u uid
    for uid in $(loginctl list-users --no-legend 2>/dev/null | awk '$1>=1000{print $1}'); do
        u="$(id -nu "$uid" 2>/dev/null)"; [ -n "$u" ] || continue
        sudo -u "$u" XDG_RUNTIME_DIR="/run/user/$uid" systemctl --user daemon-reload >/dev/null 2>&1
        sudo -u "$u" XDG_RUNTIME_DIR="/run/user/$uid" systemctl --user restart token-cert-watch.service >/dev/null 2>&1 \
            && ok "Запущено сейчас для пользователя $u"
    done
}
remove_watcher() {
    systemctl --global disable token-cert-watch.service >/dev/null 2>&1
    pkill -f "$WATCH" 2>/dev/null
    rm -f "$UNIT" "$XDG" "$WATCH"
    ok "Автоустановка сертификатов отключена"
}

# ======================= 7. Только токен: запрет ключей на диске =======================
hdimage_present() { "$CSP_SBIN"/cpconfig -hardware reader -view 2>/dev/null | grep -q HDIMAGE; }
token_only_on() {
    csp_installed || { err "Сначала нужен КриптоПро CSP"; return 1; }
    ui_yesno "Запретить хранить ключи на жёстком диске (считыватель HDIMAGE)?\n\nТогда закрытый ключ нельзя скопировать с токена на компьютер —\nподписать можно ТОЛЬКО со вставленным токеном.\n\nВнимание: если у кого-то ключи уже лежат на диске (не на токене),\nони перестанут работать.\n\nВключить?" || return
    "$CSP_SBIN"/cpconfig -hardware reader -del HDIMAGE >/dev/null 2>&1
    hdimage_present && err "Не удалось" || ok "Ключи на диске запрещены — только токен"
}
token_only_off() {
    "$CSP_SBIN"/cpconfig -hardware reader -add HDIMAGE store >/dev/null 2>&1
    hdimage_present && ok "Хранение ключей на диске снова разрешено" || err "Не удалось"
}

# ======================= 8. Проверка =======================
check_now() {
    step "Проверка"
    csp_installed || { err "КриптоПро не установлен"; return; }
    "$CSP_BIN"/csptestf -keyset -verifycontext 2>/dev/null | grep -o 'Ver:[0-9.]*.*' | head -1 | sed 's/^/  КриптоПро: /'
    for pk in jcpkcs11-2 jacartauc jcsecurbio; do if pkg_installed "$pk"; then ok "$pk установлен"; else warn "$pk не установлен"; fi; done
    echo "  Считыватели:"; "$CSP_BIN"/csptestf -enum -info -type PP_ENUMREADERS 2>/dev/null | grep -vE '^\s*$|Total|CSP|AcquireContext|OK' | sed 's/^/    /' | head -10
    echo "  Контейнеры на носителях:"; "$CSP_BIN"/csptestf -keyset -enum_cont -fqcn -verifyc 2>/dev/null | grep '\\\\' | sed 's/^/    /'
    hdimage_present && echo "  Ключи на диске: разрешены" || echo "  Ключи на диске: ЗАПРЕЩЕНЫ (только токен)"
    [ -x "$WATCH" ] && echo "  Автоустановка сертификатов: включена" || echo "  Автоустановка сертификатов: выключена"
}

do_jacarta() {
    preflight || return 1
    install_os_packages || { err "Ошибка подготовки Astra, журнал: $LOG"; return 1; }
    install_jacarta
}
do_all() {
    NEED_REBOOT=""
    preflight || return 1
    install_os_packages opensc || return 1
    install_csp || { err "Не завершена установка КриптоПро. Для отдельной установки JaCarta используйте --jacarta."; return 1; }
    if [ -z "$NOASK" ] || [ -s "$DIST/license.txt" ]; then license_ask || warn "Проверьте лицензию КриптоПро"; fi
    install_plugin || { err "Не завершена установка плагина, журнал: $LOG"; return 1; }
    install_jacarta || return $?
    install_iit_chain || return 1
    install_root_certs || return 1
    install_watcher || return 1
    if [ -z "$NOASK" ]; then token_only_on; fi
    check_now
    ok "Установка завершена. Журнал: $LOG"
    ui_msg "КриптоПро, плагин и JaCarta установлены. Перезайдите в систему и проверьте токен. Журнал: $LOG"
}

# ======================= МЕНЮ =======================
mkdir -p "$DIST"
if [ "$1" = "--now" ]; then NOASK=1; do_all; exit $?; fi
if [ "$1" = "--jacarta" ]; then NOASK=1; do_jacarta; exit $?; fi
if [ "$1" = "--certs" ]; then NOASK=1; preflight && install_iit_chain; exit $?; fi

M9="Только установить / исправить JaCarta"
M10="Установить сертификаты Минцифры и ИИТ 2026"
M1="Установить всё (что уже стоит — пропустит и сделает остальное)"
M2="Только автоустановка сертификатов с токена"
M3="Подписывать только с токеном: запретить ключи на диске"
M4="Разрешить ключи на диске (отменить запрет)"
M5="Проверить: что установлено, какие токены видны"
M8="Ввести / сменить лицензию КриптоПро"
M6="Отключить автоустановку сертификатов"
M7="Выход"
ch="$(ui_menu "Папка с дистрибутивами: $DIST\n\nЧто сделать?" "$M1" "$M9" "$M10" "$M8" "$M2" "$M3" "$M4" "$M5" "$M6" "$M7")" || ch="$M7"
case "$ch" in
    "$M1") do_all ;;
    "$M9") do_jacarta ;;
    "$M10") preflight && install_iit_chain ;;
    "$M2") install_watcher ;;
    "$M3") token_only_on ;;
    "$M4") token_only_off ;;
    "$M5") check_now ;;
    "$M8") LIC_MANUAL=1; license_ask ;;
    "$M6") remove_watcher ;;
    *) echo "Выход." ;;
esac
rc=$?
[ "$rc" -ne 0 ] && err "Действие не завершено. Журнал: $LOG"
[ -n "$CRYPTO_IN_TERM" ] && read -r -p "Enter — закрыть окно " _
exit "$rc"
