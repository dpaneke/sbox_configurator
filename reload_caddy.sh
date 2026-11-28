#!/usr/bin/env bash
# Собирает Caddyfile из шаблона и перезапускает Caddy.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ $# -gt 1 ]]; then
    echo "Использование: $0 [template_name]" >&2
    exit 2
fi
if [[ -n "${1:-}" ]]; then
    SBOX_TEMPLATE="$1"
fi
export SBOX_TEMPLATE

source "$SCRIPT_DIR/templates/load_template.sh"

if [[ "$SBOX_MODE" != "prod" ]]; then
    echo "reload_caddy.sh доступен только в режиме prod" >&2
    exit 2
fi
[[ "$EUID" -eq 0 ]] || { echo "Запустите скрипт от root" >&2; exit 1; }

CADDY_TEMPLATE="$TEMPLATE_DIR/caddy_config"
[[ -f "$CADDY_TEMPLATE" ]] || { echo "Нет шаблона Caddyfile $CADDY_TEMPLATE" >&2; exit 1; }

# Эти пути также используются setup_caddy.sh и не зависят от имени шаблона.
export SBOX_SITE_DIR="${SBOX_SITE_DIR:-/var/www/site}"
export SBOX_CERTBOT_WEBROOT="${SBOX_CERTBOT_WEBROOT:-/var/www/certbot}"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

python3 - "$CADDY_TEMPLATE" > "$tmp" <<'PY_RENDER'
import os, re, sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
pattern = re.compile(r"\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}")
print(pattern.sub(lambda match: os.environ.get(match.group(1), match.group(0)), text), end="")
PY_RENDER

leftover=$(grep -oE '\{\{[A-Za-z0-9_]+\}\}' "$tmp" | sort -u || true)
if [[ -n "$leftover" ]]; then
    echo "ОШИБКА: не заданы значения шаблона $CADDY_TEMPLATE:" >&2
    echo "$leftover" | sed 's/^/    /' >&2
    exit 1
fi

command -v caddy >/dev/null 2>&1 || { echo "Не найдена команда caddy" >&2; exit 1; }
command -v systemctl >/dev/null 2>&1 || { echo "Не найдена команда systemctl" >&2; exit 1; }
caddy validate --config "$tmp" --adapter caddyfile

backup=""
if [[ -f "$SBOX_CADDYFILE" ]]; then
    backup=$(mktemp)
    cp -p "$SBOX_CADDYFILE" "$backup"
fi

install -D -m 0644 "$tmp" "$SBOX_CADDYFILE"
if systemctl restart caddy; then
    [[ -z "$backup" ]] || rm -f "$backup"
    echo "Caddyfile обновлён из шаблона '$SBOX_TEMPLATE', Caddy перезапущен."
else
    echo "Ошибка: Caddy не перезапустился; восстанавливаю предыдущий Caddyfile." >&2
    if [[ -n "$backup" ]]; then
        install -D -m 0644 "$backup" "$SBOX_CADDYFILE"
        rm -f "$backup"
        systemctl restart caddy || echo "ВНИМАНИЕ: не удалось перезапустить Caddy на восстановленном конфиге." >&2
    else
        rm -f "$SBOX_CADDYFILE"
    fi
    exit 1
fi
