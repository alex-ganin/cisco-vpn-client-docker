#!/bin/bash

set -euf -o pipefail

# Создаем временные файлы для конфига Privoxy и пароля
PRIVOXY_CONF=$(mktemp)
TMP_PASSWORD_FILE=$(mktemp)

# Гарантируем удаление временных файлов при закрытии/падении скрипта
trap 'rm -f "${TMP_PASSWORD_FILE}" "${PRIVOXY_CONF}"' EXIT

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

# 3. Подключение к VPN через OpenConnect
if [[ -n "${OPENCONNECT_GROUP:-}" ]]; then
    # Группа задана: запускаем с флагом -g
    cat "${TMP_PASSWORD_FILE}" | openconnect --script-tun --script "ocproxy -g -D 11080" -u "${OPENCONNECT_USERNAME}" -g "${OPENCONNECT_GROUP}" --passwd-on-stdin --non-inter "${OPENCONNECT_HOST}"
else
    # Группы нет: запускаем БЕЗ флага -g
    cat "${TMP_PASSWORD_FILE}" | openconnect --script-tun --script "ocproxy -g -D 11080" -u "${OPENCONNECT_USERNAME}" --passwd-on-stdin --non-inter "${OPENCONNECT_HOST}"
fi
