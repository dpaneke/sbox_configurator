#!/usr/bin/env bash
# Полная последовательность: ставим Caddy, отдаём ему уже существующий
# certbot-сертификат (без собственного ACME-выпуска), настраиваем ACL на
# чтение приватного ключа и хук для перезагрузки Caddy после renewal.
#
# Схема портов (VLESS+Reality на публичном 443):
#   443/tcp  публичный -> sing-box (Reality); fallback -> 127.0.0.1:10443 (Caddy)
#   10443/tcp loopback -> Caddy: сайт-прикрытие + /c/* + /rules/*
#   80/tcp   публичный -> Caddy: webroot для certbot + редирект на https
# ВАЖНО: SBOX_REALITY_HANDSHAKE_PORT в set_envs.sh должен быть 10443.
#
# Домен и пути берутся из envs.sh активного шаблона — см. SBOX_TEMPLATE
# в templates/load_template.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/templates/load_template.sh"

if [[ "$SBOX_MODE" == "test" ]]; then
    echo "setup_caddy.sh изменяет системные файлы и сервисы и недоступен в режиме test" >&2
    exit 2
fi

# ---------- 1. Установка Caddy ----------
apt update
apt install -y debian-keyring debian-archive-keyring apt-transport-https curl
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
    | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
    | tee /etc/apt/sources.list.d/caddy-stable.list
apt update
apt install -y caddy

# ---------- 2. Caddyfile: раздаём конфиги/правила, TLS — от certbot ----------
# Публичный 443 занимает sing-box (VLESS+Reality); Caddy слушает 443 только
# на loopback как fallback-цель Reality. Порт 80 остаётся публичным:
# webroot для certbot + редирект на https.
mkdir -p "$SBOX_OUTPUT_DIR" "$SBOX_RULES_DIR"
SBOX_SITE_DIR="/var/www/site"
SBOX_CERTBOT_WEBROOT="/var/www/certbot"
install -d -o root -g caddy -m 0750 "$SBOX_SITE_DIR"
install -d -o root -g caddy -m 0755 "$SBOX_CERTBOT_WEBROOT"

# Создаём стартовую страницу, но не перезаписываем уже установленный сайт.
if [[ ! -f "$SBOX_SITE_DIR/index.html" ]]; then
    cat > "$SBOX_SITE_DIR/index.html" << 'EOF'
<!doctype html>
<html lang="ru">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Добро пожаловать</title>
</head>
<body>
    <h1>Добро пожаловать</h1>
    <p>Сайт работает.</p>
</body>
</html>
EOF
    chown root:caddy "$SBOX_SITE_DIR/index.html"
    chmod 0640 "$SBOX_SITE_DIR/index.html"
fi

# Caddyfile собирается из шаблона активного шаблона
# (templates/$SBOX_TEMPLATE/caddy_config): подставляются {{VAR}} из envs.sh
# шаблона и локальных констант этого скрипта.
CADDY_TEMPLATE="$TEMPLATE_DIR/caddy_config"
[[ -f "$CADDY_TEMPLATE" ]] || { echo "Нет шаблона Caddyfile $CADDY_TEMPLATE" >&2; exit 1; }

rendered=""
while IFS= read -r line || [[ -n "$line" ]]; do
    while [[ "$line" =~ \{\{([A-Za-z0-9_]+)\}\} ]]; do
        name="${BASH_REMATCH[1]}"
        val="${!name:-}"
        [[ -n "$val" ]] \
            || { echo "ОШИБКА: для {{$name}} в $CADDY_TEMPLATE нет значения (проверьте templates/$SBOX_TEMPLATE/envs.sh)" >&2; exit 1; }
        line="${line//\{\{$name\}\}/$val}"
    done
    rendered+="$line"$'\n'
done < "$CADDY_TEMPLATE"

# проверяем, что все {{VAR}} заполнились
leftover=$(grep -oE '\{\{[A-Za-z0-9_]+\}\}' <<< "$rendered" | sort -u || true)
if [[ -n "$leftover" ]]; then
    echo "ОШИБКА: в Caddyfile остались незаполненные переменные:" >&2
    echo "$leftover" | sed 's/^/    /' >&2
    exit 1
fi

printf '%s' "$rendered" > "$SBOX_CADDYFILE"

# ---------- 3. ACL: разрешаем пользователю caddy читать сертификат certbot ----------
apt install -y acl   # на случай, если setfacl ещё не установлен

setfacl -R -m u:caddy:rX \
    "$SBOX_CERT_DIR" \
    "$SBOX_CERT_ARCHIVE_DIR"

setfacl -m d:u:caddy:rX \
    "$SBOX_CERT_ARCHIVE_DIR"

# ---------- 4. Хук: после каждого продления certbot перезагружать Caddy ----------
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-caddy.sh << 'EOF'
#!/bin/sh
systemctl reload caddy
EOF
chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-caddy.sh

# ---------- 4.1 Проверка: certbot должен продлевать через webroot ----------
# Порт 80 теперь постоянно занят Caddy, поэтому standalone-продление сломается.
SBOX_RENEWAL_CONF="/etc/letsencrypt/renewal/${SBOX_DOMAIN}.conf"
if [[ -f "$SBOX_RENEWAL_CONF" ]] \
    && grep -qE '^\s*authenticator\s*=\s*standalone' "$SBOX_RENEWAL_CONF"; then
    cat << EOF
!!! ВНИМАНИЕ: certbot продлевает сертификат в режиме standalone,
!!! а порт 80 теперь постоянно занят Caddy. Переведите продление на webroot:
!!!
!!!   certbot certonly --webroot -w ${SBOX_CERTBOT_WEBROOT} \\
!!!       -d ${SBOX_DOMAIN} --force-renewal \\
!!!       --deploy-hook "systemctl reload caddy"
!!!
!!! После этого authenticator в ${SBOX_RENEWAL_CONF} станет webroot.
EOF
fi

# ---------- 5. Запуск ----------
systemctl enable --now caddy
caddy validate --config "$SBOX_CADDYFILE"
systemctl reload caddy

echo "Готово. Caddy: 10443 только на 127.0.0.1 (fallback для Reality), 80 публичный (certbot webroot + редирект)."
echo "Публичный 443 должен занимать sing-box (VLESS+Reality) — настройте его ДО переключения relay на 443."
echo "Проверка fallback:  curl -vk --resolve ${SBOX_DOMAIN}:10443:127.0.0.1 https://${SBOX_DOMAIN}:10443/"
echo "Проверка продления: certbot renew --dry-run"
echo "Не забудьте: ./gen_configs.sh и положить .srs файлы в ${SBOX_RULES_DIR}/"
