#!/usr/bin/env bash
# Полная пересборка активного шаблона (см. SBOX_TEMPLATE в templates/load_template.sh):
#   1) render_config.sh   — серверный конфиг из шаблона -> $SBOX_CONFIG_FILE
#   2) sb_users.sh sync   — залить пользователей в конфиг, sing-box check,
#                           перезапуск сервиса
#   3) gen_configs.sh     — персональные клиентские конфиги из users.json
#                           (после sync, чтобы в users.json были все ключи)
#
# Успех в prod: все {{VAR}} заполнены, JSON валиден, sing-box check пройден,
# сервис перезапущен. В test конфиги сохраняются в tests/$SBOX_TEMPLATE/.
# Ошибка на любом шаге: откат серверного конфига и каталога подписок
# к состоянию до запуска, сервис перезапущен на восстановленный конфиг.
#
# Использование:
#   ./assembly_template.sh

set -euo pipefail

SBOX_MODE="${1:-prod}"
case "$SBOX_MODE" in
    prod|test) ;;
    *) echo "Использование: $0 [prod|test]" >&2; exit 2 ;;
esac
export SBOX_MODE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/templates/load_template.sh"

# ---------- снимок состояния до пересборки (для отката) ----------
SNAPSHOT_DIR=$(mktemp -d)
trap 'rm -rf "$SNAPSHOT_DIR"' EXIT

if [[ -f "$SBOX_CONFIG_FILE" ]]; then
    cp -p "$SBOX_CONFIG_FILE" "$SNAPSHOT_DIR/config.json"
fi
if [[ -d "$SBOX_OUTPUT_DIR" ]]; then
    mkdir -p "$SNAPSHOT_DIR/output"
    cp -a "$SBOX_OUTPUT_DIR/." "$SNAPSHOT_DIR/output/"
fi

rollback() {
    echo "Откат к предыдущему состоянию..." >&2
    if [[ -f "$SNAPSHOT_DIR/config.json" ]]; then
        cp -p "$SNAPSHOT_DIR/config.json" "$SBOX_CONFIG_FILE"
    else
        rm -f "$SBOX_CONFIG_FILE"
    fi
    if [[ -d "$SNAPSHOT_DIR/output" ]]; then
        mkdir -p "$SBOX_OUTPUT_DIR"
        find "$SBOX_OUTPUT_DIR" -mindepth 1 -delete
        cp -a "$SNAPSHOT_DIR/output/." "$SBOX_OUTPUT_DIR/"
    fi
    # если сервис уже работал — перезапускаем его на восстановленный конфиг
    if [[ "$SBOX_MODE" == "prod" ]] && systemctl is-active --quiet "$SBOX_SERVICE" 2>/dev/null; then
        systemctl restart "$SBOX_SERVICE" \
            && echo "Сервис $SBOX_SERVICE перезапущен на восстановленный конфиг" >&2 \
            || echo "ВНИМАНИЕ: не удалось перезапустить $SBOX_SERVICE — проверьте вручную" >&2
    fi
}

failed_step=""
run_step() {
    local step_name="$1"; shift
    echo "==> $step_name"
    if ! "$@"; then
        failed_step="$step_name"
        return 1
    fi
}

run_step "render_config.sh — серверный конфиг из шаблона" \
    "$SCRIPT_DIR/render_config.sh" || true

if [[ -z "$failed_step" ]]; then
    run_step "sb_users.sh sync — пользователи в конфиг, sing-box check, перезапуск" \
        "$SCRIPT_DIR/sb_users.sh" sync || true
fi

if [[ -z "$failed_step" ]]; then
    run_step "gen_configs.sh — персональные клиентские конфиги" \
        "$SCRIPT_DIR/gen_configs.sh" || true
fi

if [[ -n "$failed_step" ]]; then
    echo "" >&2
    echo "ОШИБКА ПЕРЕСБОРКИ ШАБЛОНА '$SBOX_TEMPLATE': шаг '$failed_step' завершился неудачно." >&2
    rollback
    echo "Предыдущее состояние восстановлено." >&2
    exit 1
fi

# ---------- сводка ----------
users_count=$(jq length "$SBOX_USERS_FILE" 2>/dev/null || echo 0)
configs_count=$(find "$SBOX_OUTPUT_DIR" -maxdepth 1 -name '*.json' 2>/dev/null | wc -l | tr -d ' ')

echo ""
echo "Шаблон '$SBOX_TEMPLATE' успешно пересобран:"
if [[ "$SBOX_MODE" == "prod" ]]; then
    echo "  серверный конфиг:  $SBOX_CONFIG_FILE (sing-box check пройден, $SBOX_SERVICE перезапущен)"
else
    echo "  серверный конфиг:  $SBOX_CONFIG_FILE (тестовая сборка, сервис не затронут)"
fi
echo "  пользователей:     $users_count в $SBOX_USERS_FILE"
echo "  клиентских конфигов: $configs_count в $SBOX_OUTPUT_DIR"
echo "  ссылки подписки:   https://${SBOX_DOMAIN}/c/<имя>__<токен>.json (см. вывод gen_configs.sh выше)"
