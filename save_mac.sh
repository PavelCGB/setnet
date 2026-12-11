#!/bin/bash
export LC_ALL=C
if ! command -v nmcli >/dev/null 2>&1; then
    echo "[ОШИБКА] NetworkManager не установлен"
    exit 1
fi
generate_mac() {
    local bytes
    read -ra bytes <<< "$(od -An -N6 -tu1 /dev/urandom)"
    [ "${#bytes[@]}" -eq 6 ] || return 1
    printf '%02X:%02X:%02X:%02X:%02X:%02X\n' "$(( (bytes[0] & 252) | 2 ))" "${bytes[1]}" "${bytes[2]}" "${bytes[3]}" "${bytes[4]}" "${bytes[5]}"
}
echo "=== MAC Manager — Astra Linux ==="
mapfile -t profiles < <(nmcli -t -f UUID,TYPE connection show | awk -F: '$2 == "802-3-ethernet" || $2 == "ethernet" {print $1}')
if [ ${#profiles[@]} -eq 0 ]; then
    echo "[ОШИБКА] Подключения не найдены"
    exit 1
fi
for i in "${!profiles[@]}"; do
    name=$(nmcli -g connection.id connection show "${profiles[$i]}")
    echo "$((i+1)). $name"
done
read -rp "Выберите сеть: " num
if ! [[ "$num" =~ ^[0-9]{1,6}$ ]] || (( 10#$num < 1 || 10#$num > ${#profiles[@]} )); then
    echo "[ОШИБКА] Неверный номер"
    exit 1
fi
uuid="${profiles[$((10#$num-1))]}"
echo "1. Сгенерировать случайный MAC"
echo "2. Ввести MAC вручную"
echo "3. Восстановить заводской MAC"
read -rp "Выберите действие: " action
case "$action" in
    1) mac=$(generate_mac) || exit 1; echo "[OK] Новый MAC: $mac" ;;
    2) read -rp "Введите MAC: " mac
       if ! [[ "$mac" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]] || ! [[ "${mac:1:1}" =~ [26AaEe] ]]; then
           echo "[ОШИБКА] Некорректный локальный MAC"
           exit 1
       fi ;;
    3) mac="permanent" ;;
    *) echo "[ОШИБКА] Неверное действие"; exit 1 ;;
esac
echo "Изменяйте MAC только в сетях, где это разрешено."
if sudo nmcli connection modify "$uuid" 802-3-ethernet.cloned-mac-address "$mac"; then
    echo "[OK] MAC успешно сохранён"
else
    echo "[ОШИБКА] Не удалось сохранить MAC"
    exit 1
fi
read -rp "Переподключить сеть сейчас? (y/n): " answer
if [[ "$answer" == "y" ]]; then
    sudo nmcli connection down "$uuid"
    if sudo nmcli connection up "$uuid"; then
        echo "[OK] Сеть подключена"
    else
        echo "[ОШИБКА] Не удалось подключить сеть"
        exit 1
    fi
fi
echo "Сохранённая настройка MAC:"
nmcli -g 802-3-ethernet.cloned-mac-address connection show "$uuid"
