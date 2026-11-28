#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(dirname "${BASH_SOURCE[0]}")"
source "$SCRIPT_DIR/templates/load_template.sh"
source "$SCRIPT_DIR/templates/$SBOX_TEMPLATE/envs.sh"

DOMAIN=$SBOX_DOMAIN

CERT="/var/lib/caddy/.local/share/caddy/certificates/acme-v02.api.letsencrypt.org-directory/$DOMAIN/$DOMAIN.crt"
KEY="/var/lib/caddy/.local/share/caddy/certificates/acme-v02.api.letsencrypt.org-directory/$DOMAIN/$DOMAIN.key"

STATE_DIR="/var/lib/sing-box-cert-sync"
STATE="$STATE_DIR/fingerprint"

# Проверяем наличие файлов
test -s "$CERT"
test -s "$KEY"

# Проверяем корректность сертификата и ключа
openssl x509 -in "$CERT" -noout
openssl pkey -in "$KEY" -noout

# Проверяем, что сертификат соответствует приватному ключу
CERT_PUB=$(openssl x509 -in "$CERT" -pubkey -noout |
    openssl pkey -pubin -outform DER | sha256sum | awk '{print $1}')

KEY_PUB=$(openssl pkey -in "$KEY" -pubout -outform DER |
    sha256sum | awk '{print $1}')

if [ "$CERT_PUB" != "$KEY_PUB" ]; then
    echo "Certificate and private key do not match"
    exit 1
fi

# Вычисляем общий fingerprint
NEW=$(sha256sum "$CERT" "$KEY" | sha256sum | awk '{print $1}')

mkdir -p "$STATE_DIR"

# Если сертификат не изменился, выходим
if [ -f "$STATE" ] && [ "$(cat "$STATE")" = "$NEW" ]; then
    exit 0
fi

echo "Certificate changed. Restarting sing-box..."

systemctl restart sing-box
systemctl is-active --quiet sing-box

# Сохраняем fingerprint только после успешного рестарта
echo "$NEW" > "$STATE.tmp"
mv "$STATE.tmp" "$STATE"

echo "sing-box successfully restarted"
