#!/bin/bash
# SetNet: отдельный установщик цепочки Минцифры / АО ИИТ (К3) 2026.
# Astra Linux SE 1.7/1.8 amd64, установленный КриптоПро CSP 5.
# Запуск: sudo bash certs.sh. Не требует сети, токена или PIN.
set -u
[ "$(id -u)" = 0 ] || { echo "Запустите: sudo bash certs.sh" >&2; exit 1; }
version="$(cat /etc/astra_version 2>/dev/null)"
case "$version" in 1.7*|1.8*) ;; *) echo "Требуется Astra Linux 1.7 или 1.8." >&2; exit 1;; esac
[ "$(dpkg --print-architecture)" = amd64 ] || { echo "Требуется amd64." >&2; exit 1; }
CSP_BIN=/opt/cprocsp/bin/amd64
WORK="$(mktemp -d /tmp/setnet-certs.XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
LOG="$(mktemp /var/log/setnet-certs.XXXXXX.log)" || exit 1
chmod 600 "$LOG"
ok() { echo "[OK] $*"; }
err() { echo "[X] $*" >&2; }
step() { printf '\n== %s ==\n' "$*"; }
log_run() { "$@" 2>&1 | tee -a "$LOG"; return "${PIPESTATUS[0]}"; }
echo "Журнал: $LOG"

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

install_iit_chain
exit $?
