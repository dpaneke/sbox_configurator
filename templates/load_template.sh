#!/usr/bin/env bash
# Подключает окружение активного шаблона. Все скрипты проекта включают этот файл:
#   SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "$SCRIPT_DIR/templates/load_template.sh"
#
# Активный шаблон — имя подпапки в templates/, чьи файлы
# (server_config.json, user_config.json, envs.sh) используются при сборке.
# Чтобы переключиться на другой шаблон, поменяйте SBOX_TEMPLATE ниже.
SBOX_TEMPLATE="vless-reality-r1r2"
# Режим можно переопределить при запуске: SBOX_MODE=test ./assembly_template.sh
SBOX_MODE="${SBOX_MODE:-prod}"

TEMPLATES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VPN_DIR="$(dirname "$TEMPLATES_DIR")"

[[ "$SBOX_MODE" == "prod" || "$SBOX_MODE" == "test" ]] \
    || { echo "SBOX_MODE должен быть 'prod' или 'test'" >&2; return 2; }

[[ "$SBOX_TEMPLATE" =~ ^[A-Za-z0-9_-]+$ ]] \
    || { echo "SBOX_TEMPLATE должен быть именем подпапки в $TEMPLATES_DIR" >&2; return 2; }

TEMPLATE_DIR="$TEMPLATES_DIR/$SBOX_TEMPLATE"
[[ -f "$TEMPLATE_DIR/envs.sh" ]] || { echo "Нет envs.sh шаблона '$SBOX_TEMPLATE' ($TEMPLATE_DIR/envs.sh)" >&2; return 1; }
source "$TEMPLATE_DIR/envs.sh"

if [[ "$SBOX_MODE" == "test" ]]; then
    TEST_TEMPLATE_DIR="$VPN_DIR/tests/$SBOX_TEMPLATE"
    export SBOX_CONFIG_FILE="$TEST_TEMPLATE_DIR/server/config.json"
    export SBOX_OUTPUT_DIR="$TEST_TEMPLATE_DIR/users"
    export SBOX_SERVICE=""
fi

# users.json — единый источник истины в корне репо: его версионирует git,
# sb_users.sh add/del/sync пишут изменения и ключи обратно в него.
# Переопределяет значение из envs.sh шаблона, чтобы все шаблоны делили один список.
export SBOX_USERS_FILE="$VPN_DIR/users.json"

# Шаблоны лежат рядом с envs.sh, а не в /etc/sing-box: sing-box запускается с
# `-C /etc/sing-box` и подхватывает ВСЕ *.json из этой папки — шаблон с
# {{PLACEHOLDER}} невалиден как JSON и сервис не стартует, если он там.
export SBOX_TEMPLATE TEMPLATE_DIR SBOX_MODE
export SBOX_CONFIG_TEMPLATE="$TEMPLATE_DIR/server_config.json"
export SBOX_CLIENT_TEMPLATE="$TEMPLATE_DIR/user_config.json"
