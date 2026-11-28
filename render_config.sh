#!/usr/bin/env bash
# Собирает конфиг сервера из шаблона активного шаблона
# (templates/$SBOX_TEMPLATE/server_config.json + его envs.sh). Используется при
# первой установке, при переезде на новый сервер и при правке
# templates/$SBOX_TEMPLATE/envs.sh — домен/порты/секреты применятся в реальном
# конфиге sing-box. Какой шаблон активен — см. SBOX_TEMPLATE в templates/load_template.sh.
#
# Пользователей (vless/hy2/naive) этот скрипт не трогает — секции "users"
# в шаблоне пустые, их заполняет sb_users.sh sync (на основе users.json).
# Поэтому здесь проверяется только синтаксис JSON и отсутствие незаполненных
# {{VAR}}, а не `sing-box check` — с пустыми users некоторые инбаунды (naive)
# не проходят полную проверку, она происходит позже, внутри sb_users.sh sync,
# когда users уже заполнены.
#
# Использование:
#   ./render_config.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/templates/load_template.sh"

command -v jq >/dev/null || { echo "Нужен jq" >&2; exit 1; }

[[ -f "$SBOX_CONFIG_TEMPLATE" ]] || { echo "Нет шаблона $SBOX_CONFIG_TEMPLATE" >&2; exit 1; }

# Имена плейсхолдеров совпадают с именами переменных окружения.
# Новые переменные шаблона не требуют изменений этого обработчика.
cfg=$(python3 - "$SBOX_CONFIG_TEMPLATE" <<'PY_RENDER'
import os, re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
print(re.sub(r"\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}", lambda m: os.environ.get(m.group(1), ""), text), end="")
PY_RENDER
)

# сначала проверяем незаполненные {{VAR}} (иначе невалидный JSON маскирует
# понятную ошибку), затем валидность JSON
leftover=$(grep -oE '\{\{[A-Za-z0-9_]+\}\}' <<< "$cfg" | sort -u || true)
if [[ -n "$leftover" ]]; then
    echo "ОШИБКА: не заполнены переменные шаблона $SBOX_CONFIG_TEMPLATE:" >&2
    echo "$leftover" | sed 's/^/    /' >&2
    echo "Добавьте их значения в templates/$SBOX_TEMPLATE/envs.sh" >&2
    exit 1
fi

jq empty <<< "$cfg" || { echo "ОШИБКА: результат не валидный JSON" >&2; exit 1; }

mkdir -p "$(dirname "$SBOX_CONFIG_FILE")"
tmp=$(mktemp)
printf '%s' "$cfg" > "$tmp"

if [[ -f "$SBOX_CONFIG_FILE" ]]; then
    cp -p "$SBOX_CONFIG_FILE" "$SBOX_CONFIG_FILE.bak"
fi
mv "$tmp" "$SBOX_CONFIG_FILE"

echo "Готово: $SBOX_CONFIG_FILE пересобран из шаблона '$SBOX_TEMPLATE' (users пока пустые)."
echo "Дальше: sb_users.sh sync — чтобы залить пользователей из $SBOX_USERS_FILE и пройти sing-box check"
