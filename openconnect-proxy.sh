#!/bin/bash

set -euf -o pipefail

# Создаем временные файлы для конфига Privoxy и пароля
PRIVOXY_CONF=$(mktemp)
TMP_PASSWORD_FILE=$(mktemp)

# PID процесса openconnect (нужен, чтобы убить его при остановке контейнера)
OC_PID=""

# Гарантируем удаление временных файлов при закрытии/падении скрипта
cleanup() {
    rm -f "${TMP_PASSWORD_FILE}" "${PRIVOXY_CONF}"
}
trap cleanup EXIT

# При остановке контейнера (docker stop) убиваем openconnect и завершаемся,
# чтобы не уходить в переподключение
on_signal() {
    if [[ -n "${OC_PID}" ]]; then
        kill "${OC_PID}" 2>/dev/null || true
    fi
    exit 0
}
trap on_signal TERM INT

# Генерируем минимальный рабочий конфиг Privoxy на лету
cat <<EOF > "${PRIVOXY_CONF}"
# Слушаем все интерфейсы на порту 8123
listen-address  0.0.0.0:8123

# Перенаправляем весь трафик (/) в локальный SOCKS5, который поднимет ocproxy
forward-socks5  /       127.0.0.1:11080 .

# Отключаем лишнее логирование для ускорения работы
debug 0
EOF

# Запускаем privoxy в фоне
privoxy --no-daemon "${PRIVOXY_CONF}" &


# 2. Безопасная обработка пароля для VPN
if [[ -n "${OPENCONNECT_PASSWORD:-}" ]]; then
    echo "${OPENCONNECT_PASSWORD}" > "${TMP_PASSWORD_FILE}"
elif [[ -n "${OPENCONNECT_PASSWORD_FILE:-}" ]]; then
    if [[ -r "${OPENCONNECT_PASSWORD_FILE}" ]]; then
        cat "${OPENCONNECT_PASSWORD_FILE}" > "${TMP_PASSWORD_FILE}"
    else
        if [[ -e "${OPENCONNECT_PASSWORD_FILE}" ]]; then
            >&2 echo "OPENCONNECT_PASSWORD_FILE ${OPENCONNECT_PASSWORD_FILE} exists but is not readable"
            exit 1
        else
            >&2 echo "OPENCONNECT_PASSWORD_FILE ${OPENCONNECT_PASSWORD_FILE} does not exist"
            exit 1
        fi
    fi
else
    >&2 echo "Must specify either OPENCONNECT_PASSWORD or OPENCONNECT_PASSWORD_FILE"
    exit 2
fi

# 3. Подключение к VPN через OpenConnect с автопереподключением
# RECONNECT_DELAY        — пауза между попытками (в секундах)
# MAX_RECONNECT_ATTEMPTS — сколько неудачных попыток подряд считать отказом
RECONNECT_DELAY="${RECONNECT_DELAY:-10}"
MAX_RECONNECT_ATTEMPTS="${MAX_RECONNECT_ATTEMPTS:-3}"
# Если openconnect проработал дольше этого порога (секунд), считаем, что VPN был
# подключён успешно, и счётчик неудачных попыток сбрасывается.
SESSION_OK_THRESHOLD=120

attempts=0

while true; do
    START_TS=$(date +%s)
    RC=0
    if [[ -n "${OPENCONNECT_GROUP:-}" ]]; then
        # Группа задана: запускаем с флагом -g
        openconnect --script-tun --script "ocproxy -g -D 11080" -u "${OPENCONNECT_USERNAME}" -g "${OPENCONNECT_GROUP}" --passwd-on-stdin --non-inter "${OPENCONNECT_HOST}" < "${TMP_PASSWORD_FILE}" &
    else
        # Группы нет: запускаем БЕЗ флага -g
        openconnect --script-tun --script "ocproxy -g -D 11080" -u "${OPENCONNECT_USERNAME}" --passwd-on-stdin --non-inter "${OPENCONNECT_HOST}" < "${TMP_PASSWORD_FILE}" &
    fi
    OC_PID=$!
    wait "${OC_PID}" || RC=$?
    OC_PID=""
    UPTIME=$(( $(date +%s) - START_TS ))

    if (( UPTIME >= SESSION_OK_THRESHOLD )); then
        # VPN проработо дольше порога — соединение было установлено. Сбрасываем счётчик.
        attempts=0
        >&2 echo "VPN-соединение разорвано (код ${RC}). Переподключение через ${RECONNECT_DELAY} сек..."
    else
        # Попытка «не дожила» до порога — считаем её неудачной
        attempts=$((attempts + 1))
        if (( attempts >= MAX_RECONNECT_ATTEMPTS )); then
            >&2 echo "Не удалось подключиться к VPN после ${MAX_RECONNECT_ATTEMPTS} попыток — прекращаю работу."
            exit 0
        fi
        >&2 echo "Попытка подключения неудачна (код ${RC}), ${attempts}/${MAX_RECONNECT_ATTEMPTS}. Переподключение через ${RECONNECT_DELAY} сек..."
    fi

    # sleep в фоне + wait: чтобы docker stop прерывал ожидание сразу, а не по истечении задержки
    sleep "${RECONNECT_DELAY}" &
    wait $!
done
