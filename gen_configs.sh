#!/usr/bin/env bash
# Генерирует персональные sing-box конфиги из шаблона пользователя
# (templates/$SBOX_TEMPLATE/user_config.json) + users.json. Нужны jq и openssl
# (обычно уже есть). Окружение берётся из активного шаблона — см.
# templates/load_template.sh (переменная SBOX_TEMPLATE).
#
# Ожидаемый формат users.json:
# [
#   {"name": "alice", "uuid": "0459f77a-...", "password": "..."},
#   {"name": "bob",   "uuid": "...",          "password": "..."}
# ]
#
# Имя выходного файла — username__HMAC-токен.json: имя видно для удобства
# (сразу понятно, чей файл), а токен — секретная часть, без знания SECRET
# его не подобрать, поэтому конфиг всё равно нельзя угадать по одному нику.
# Запускайте заново после каждого add/delete в users.json.
#
# Использование:
#   ./gen_configs.sh              — перегенерировать всех
#   ./gen_configs.sh alice        — только alice (напечатать/обновить её ссылку)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/templates/load_template.sh"

TARGET_USER="${1:-}"

for bin in jq openssl; do
    command -v "$bin" >/dev/null || { echo "Нужен $bin, поставьте: apt install -y $bin"; exit 1; }
done

[[ -f "$SBOX_CLIENT_TEMPLATE" ]] || { echo "Нет шаблона $SBOX_CLIENT_TEMPLATE" >&2; exit 1; }

if [[ "$SBOX_MODE" == "test" ]]; then
    rm -f "$SBOX_OUTPUT_DIR"/*.json 2>/dev/null || true
fi
mkdir -p "$SBOX_OUTPUT_DIR"

token_for() {
    # HMAC-SHA256(SBOX_SUBSCRIPTION_SECRET, name), первые 20 hex-символов
    printf '%s' "$1" \
        | openssl dgst -sha256 -hmac "$SBOX_SUBSCRIPTION_SECRET" -binary \
        | od -An -tx1 \
        | tr -d ' \n' \
        | cut -c1-20
}

# Проверяет, что после подстановки в тексте не осталось {{PLACEHOLDER}}.
check_no_placeholders() {
    local text="$1" label="$2" leftover
    leftover=$(grep -oE '\{\{[A-Za-z0-9_]+\}\}' <<< "$text" | sort -u || true)
    if [[ -n "$leftover" ]]; then
        echo "ОШИБКА: у $label остались незаполненные переменные шаблона:" >&2
        echo "$leftover" | sed 's/^/    /' >&2
        echo "Добавьте их значения в templates/$SBOX_TEMPLATE/envs.sh" >&2
        return 1
    fi
}

count=0
while IFS= read -r user; do
    name=$(jq -r '.name' <<< "$user")
    uuid=$(jq -r '.uuid' <<< "$user")
    password=$(jq -r '.password' <<< "$user")
    token=$(token_for "$name")

    cfg=$(python3 - "$SBOX_CLIENT_TEMPLATE" "$uuid" "$name" "$password" <<'PY_RENDER'
import os, re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
values = dict(os.environ)
values.update(UUID=sys.argv[2], NAME=sys.argv[3], PASSWORD=sys.argv[4])
print(re.sub(r"\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}", lambda m: values.get(m.group(1), ""), text), end="")
PY_RENDER
    )

    # сначала проверяем незаполненные {{VAR}} (иначе невалидный JSON маскирует
    # понятную ошибку), затем валидность JSON
    if ! check_no_placeholders "$cfg" "$name"; then
        continue
    fi

    if ! jq empty <<< "$cfg" 2>/dev/null; then
        echo "ОШИБКА: конфиг для $name получился невалидным JSON, пропускаю" >&2
        continue
    fi

    out_path="${SBOX_OUTPUT_DIR}/${name}__${token}.json"
    printf '%s' "$cfg" > "$out_path"
    echo "$name: https://${SBOX_DOMAIN}/c/${name}__${token}.json"
    count=$((count + 1))
done < <(
    if [[ -n "$TARGET_USER" ]]; then
	    jq -c --arg name "$TARGET_USER" '.[] | select(.name == $name and .manual != true)' "$SBOX_USERS_FILE"
    else
        jq -c '.[] | select(.manual != true)' "$SBOX_USERS_FILE"
    fi
)

if [[ "$count" -eq 0 ]]; then
    if [[ -n "$TARGET_USER" ]]; then
        echo "Пользователь '$TARGET_USER' не найден в $SBOX_USERS_FILE" >&2
    else
        echo "ОШИБКА: не сгенерировано ни одного конфига (проверьте $SBOX_USERS_FILE и шаблон $SBOX_CLIENT_TEMPLATE)" >&2
    fi
    exit 1
fi

echo "Готово: сгенерировано $count конфигов в $SBOX_OUTPUT_DIR"
