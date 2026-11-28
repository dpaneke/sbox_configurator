#!/usr/bin/env bash
# Константы шаблона "main" — единый источник истины для домена, портов,
# секретов и путей инфраструктуры sing-box.
#
# Этот файл подключается через templates/load_template.sh — активный шаблон
# задаётся переменной SBOX_TEMPLATE в начале того файла. Остальные скрипты
# (sb_users.sh, gen_configs.sh, render_config.sh, setup_caddy.sh,
# assembly_template.sh) сами его подключают и значения отсюда используют.
#
# При переезде на новый сервер меняйте значения ТОЛЬКО здесь, затем:
#   1) ./assembly_template.sh — пересобрать всё и залить пользователей
#   либо вручную:
#   1) ./render_config.sh     — пересобрать /etc/sing-box/config.json из шаблона
#   2) ./sb_users.sh sync     — залить текущих пользователей в новый конфиг
#   3) ./gen_configs.sh       — перегенерировать персональные ссылки подписки
#   4) ./setup_caddy.sh       — поставить/настроить Caddy под новый домен
set -euo pipefail

# ---------- Домен и секрет подписки ----------
export SBOX_DOMAIN_1="SBOX_DOMAIN_1"
export SBOX_DOMAIN_2="SBOX_DOMAIN_2"
export SBOX_DOMAIN="$SBOX_DOMAIN_1"
export SBOX_SUBSCRIPTION_SECRET="SBOX_SUBSCRIPTION_SECRET"

# ---------- Порты инбаундов/аутбаундов sing-box ----------
export SBOX_PORT_VLESS_REALITY=65535
export SBOX_PORT_HYSTERIA2=65535
export SBOX_PORT_NAIVE=65535
export SBOX_PORT_CADDY=65535
export SBOX_PORT_CLASH_API=65535

# ---------- systemd-сервис ----------
export SBOX_SERVICE="sing-box"

# ---------- outbound-тег ----------
# На B: весь исходящий трафик идёт напрямую в интернет.
export SBOX_OUTBOUND_TAG="direct"

# ---------- Reality (vless-reality) ----------
export SBOX_REALITY_PRIVATE_KEY="SBOX_REALITY_PRIVATE_KEY"
export SBOX_REALITY_PUBLIC_KEY="SBOX_REALITY_PUBLIC_KEY"
export SBOX_REALITY_SHORT_ID="SBOX_REALITY_SHORT_ID"
export SBOX_REALITY_SERVER_NAME="SBOX_REALITY_SERVER_NAME"
export SBOX_REALITY_HANDSHAKE_SERVER="127.0.0.1"
export SBOX_REALITY_HANDSHAKE_PORT=443

export SBOX_UUID_CASCADE="SBOX_UUID_CASCADE"
export SBOX_DOMAIN_CASCADE="SBOX_DOMAIN_CASCADE"

# ---------- Hysteria2 obfs ----------
export SBOX_OBFS_PASSWORD="SBOX_OBFS_PASSWORD"

# ---------- Пути: sing-box ----------
export SBOX_ETC_DIR="/etc/sing-box"
export SBOX_CONFIG_FILE="${SBOX_ETC_DIR}/config.json"

# ---------- Пути: сайт подписки (Caddy) ----------
export SBOX_WWW_SUB_DIR="/var/www/sub"
export SBOX_OUTPUT_DIR="${SBOX_WWW_SUB_DIR}/c"
export SBOX_RULES_DIR="${SBOX_WWW_SUB_DIR}/rules"
export SBOX_CADDYFILE="/etc/caddy/Caddyfile"

# ---------- Пути: сертификаты certbot ----------
export SBOX_CERT_DIR="/etc/letsencrypt/live/${SBOX_DOMAIN}"
export SBOX_CERT_ARCHIVE_DIR="/etc/letsencrypt/archive/${SBOX_DOMAIN}"
export SBOX_CERT_FULLCHAIN="${SBOX_CERT_DIR}/fullchain.pem"
export SBOX_CERT_PRIVKEY="${SBOX_CERT_DIR}/privkey.pem"
