#!/usr/bin/env bash
# Устанавливает Cloudflare WARP на Ubuntu и включает локальный proxy mode.
set -euo pipefail

die() {
    echo "Ошибка: $*" >&2
    exit 1
}

[[ -r /etc/os-release ]] || die "не найден /etc/os-release"
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || die "скрипт предназначен для Ubuntu (обнаружено: ${ID:-unknown})"

ubuntu_codename="${VERSION_CODENAME:-}"
[[ -n "$ubuntu_codename" ]] || die "не удалось определить кодовое имя Ubuntu из /etc/os-release"

for command in curl gpg; do
    command -v "$command" >/dev/null 2>&1 || die "не найдена команда '$command'"
done

if [[ "$EUID" -eq 0 ]]; then
    SUDO=()
else
    command -v sudo >/dev/null 2>&1 || die "для установки нужен root или sudo"
    SUDO=(sudo)
fi

keyring=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
repo_file=/etc/apt/sources.list.d/cloudflare-client.list

echo "Установка Cloudflare WARP для Ubuntu $ubuntu_codename"
"${SUDO[@]}" rm -f "$keyring"
"${SUDO[@]}" install -d -m 0755 /usr/share/keyrings
curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg \
    | "${SUDO[@]}" gpg --yes --dearmor --output "$keyring"

echo "deb [signed-by=$keyring] https://pkg.cloudflareclient.com/ $ubuntu_codename main" \
    | "${SUDO[@]}" tee "$repo_file" >/dev/null

"${SUDO[@]}" apt-get update
"${SUDO[@]}" apt-get install -y cloudflare-warp whois

warp-cli registration new
warp-cli mode proxy
warp-cli connect
warp-cli status

echo "Проверка адреса через WARP proxy..."
ip=$(curl --fail --show-error --silent \
    --proxy socks5h://127.0.0.1:40000 https://ifconfig.me) \
    || die "не удалось получить адрес через WARP proxy на 127.0.0.1:40000"
echo "WARP IP: $ip"
whois "$ip"

if command -v ufw >/dev/null 2>&1; then
    "${SUDO[@]}" ufw allow 40000
else
    echo "ВНИМАНИЕ: ufw не установлен; правило для порта 40000 не добавлено." >&2
fi

echo "Cloudflare WARP установлен и подключён в режиме proxy."
