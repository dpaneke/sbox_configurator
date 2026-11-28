#!/usr/bin/env bash
# sb-users — пользователи sing-box: VLESS Reality (uuid) + Hysteria2 и Naive (общий password)
#
#   sb-users add NAME     добавить пользователя
#   sb-users del NAME     удалить пользователя
#   sb-users list         список пользователей
#   sb-users link NAME    ссылка-подписка для NAME (вставляется в sing-box клиент)
#   sb-users sync         залить всех текущих пользователей в CONFIG_FILE
#                         (нужно после render_config.sh, который пишет users: [])
#
# users.json — единый источник истины в корне репо (см. templates/load_template.sh):
# add/del/sync пишут изменения обратно в него.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/templates/load_template.sh"

USERS_FILE="$SBOX_USERS_FILE"
CONFIG_FILE="$SBOX_CONFIG_FILE"
SERVICE="$SBOX_SERVICE"

# должны ТОЧНО совпадать с тем, что прописано в gen_configs.sh —
# иначе токен здесь и токен реально сгенерированного файла разойдутся
SUB_DOMAIN="$SBOX_DOMAIN"
SUBSCRIPTION_SECRET="$SBOX_SUBSCRIPTION_SECRET"

die() { echo "Ошибка: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "не найдена команда '$1' (apt install $1)"; }

init() {
  need jq; need openssl
  if [[ "$SBOX_MODE" == "prod" ]]; then
    [[ $EUID -eq 0 ]] || die "запустите от root"
    need sing-box
  fi
  [[ -f "$CONFIG_FILE" ]] || die "нет конфига $CONFIG_FILE"
  if [[ ! -f "$USERS_FILE" ]]; then
    mkdir -p "$(dirname "$USERS_FILE")"
    echo "[]" > "$USERS_FILE"
    chmod 600 "$USERS_FILE"
  fi
  jq -e 'type == "array"' "$USERS_FILE" >/dev/null 2>&1 \
    || die "$USERS_FILE должен содержать JSON-массив"
  # Требуем только наличие vless-inbound; какие ещё inbound'ы есть (hy2, naive)
  # и как они названы — решает шаблон: sync заполняет users по ТИПУ inbound'а,
  # привязки к конкретным тегам нет.
  jq -e 'any(.inbounds[]; .type == "vless")' "$CONFIG_FILE" >/dev/null \
    || die "в конфиге нет inbound типа vless"
}

valid_name() {
  [[ "$1" =~ ^[A-Za-z0-9_-]{1,32}$ ]] \
    || die "имя: только латиница, цифры, _ и - (до 32 символов)"
}

exists() { jq -e --arg n "$1" 'any(.[]; .name == $n)' "$USERS_FILE" >/dev/null; }

# Записывает пользователей из файла $1 в конфиг, проверяет его и перезапускает sing-box.
sync_config() {
  local users="$1" tmp
  if [[ $(jq length "$users") -eq 0 ]]; then
    echo "Ошибка: в списке нет ни одного пользователя, конфиг не изменён" >&2
    return 1
  fi
  tmp=$(mktemp) || return 1   # во /tmp, не в папке конфига
  if ! jq --slurpfile u "$users" '
        .inbounds |= map(
          if   .type == "vless"     then .users = ($u[0] | map({name, uuid, flow: "xtls-rprx-vision"}))
          elif .type == "hysteria2" then .users = ($u[0] | map({name, password}))
          elif .type == "naive"     then .users = ($u[0] | map({username: .name, password}))
          else . end)' "$CONFIG_FILE" > "$tmp"; then
    rm -f "$tmp"; return 1
  fi
  if command -v sing-box >/dev/null 2>&1; then
    if ! sing-box check -c "$tmp"; then
      echo "Ошибка: sing-box check не прошёл, конфиг не изменён" >&2
      rm -f "$tmp"; return 1
    fi
  elif [[ "$SBOX_MODE" == "prod" ]]; then
    echo "Ошибка: не найдена команда 'sing-box'" >&2
    rm -f "$tmp"; return 1
  fi
  cp -p "$CONFIG_FILE" "$CONFIG_FILE.bak" || { rm -f "$tmp"; return 1; }
  chmod --reference="$CONFIG_FILE" "$tmp"
  mv "$tmp" "$CONFIG_FILE" || return 1
  if [[ "$SBOX_MODE" == "test" ]]; then
    echo "Тестовый конфиг обновлён: $CONFIG_FILE (сервис не запускался)"
  elif systemctl restart "$SERVICE"; then
    echo "Конфиг обновлён, $SERVICE перезапущен (бэкап: $CONFIG_FILE.bak)"
  else
    echo "Ошибка: $SERVICE не перезапустился, конфиг откачен из $CONFIG_FILE.bak" >&2
    cp -p "$CONFIG_FILE.bak" "$CONFIG_FILE"
    return 1
  fi
}

# Сначала обновляем конфиг, и только при успехе сохраняем users.json — так они не разойдутся.
commit_users() {
  local new="$1"
  if sync_config "$new"; then
    if [[ "$new" != "$USERS_FILE" ]]; then
      install -m 600 "$new" "$USERS_FILE"
      rm -f "$new"
    fi
  else
    [[ "$new" == "$USERS_FILE" ]] || rm -f "$new"
    die "изменения не применены"
  fi
}

# HMAC-SHA256(SUBSCRIPTION_SECRET, name), первые 20 hex-символов —
# та же формула, что token_for() в gen_configs.sh/.py
token_for() {
  printf '%s' "$1" \
    | openssl dgst -sha256 -hmac "$SUBSCRIPTION_SECRET" -binary \
    | od -An -tx1 \
    | tr -d ' \n' \
    | cut -c1-20
}

cmd_add() {
  local name="${1:-}" uuid pass tmp
  [[ -n "$name" ]] || die "укажите имя: sb-users add NAME"
  valid_name "$name"
  exists "$name" && die "пользователь '$name' уже существует"
  uuid=$(sing-box generate uuid)
  pass=$(openssl rand -hex 32)
  tmp=$(mktemp)
  jq --arg n "$name" --arg u "$uuid" --arg p "$pass" \
     '. + [{name: $n, uuid: $u, password: $p}]' \
     "$USERS_FILE" > "$tmp"
  commit_users "$tmp"
  echo "Пользователь '$name' добавлен."
}

cmd_del() {
  local name="${1:-}" tmp
  [[ -n "$name" ]] || die "укажите имя: sb-users del NAME"
  exists "$name" || die "пользователь '$name' не найден"
  tmp=$(mktemp)
  jq --arg n "$name" 'map(select(.name != $n))' "$USERS_FILE" > "$tmp"
  commit_users "$tmp"
  echo "Пользователь '$name' удалён."
}

cmd_list() {
  jq -r '.[].name' "$USERS_FILE"
}

cmd_link() {
  local name="${1:-}" token
  [[ -n "$name" ]] || die "укажите имя: sb-users link NAME"
  exists "$name" || die "пользователь '$name' не найден"
  token=$(token_for "$name")
  echo "https://${SUB_DOMAIN}/c/${name}__${token}.json"
}

# Заливает всех пользователей из USERS_FILE в CONFIG_FILE — нужно после
# render_config.sh (там users: [] пустые) или если конфиг был пересоздан вручную.
cmd_sync() {
  commit_users "$USERS_FILE"
}

usage() {
  sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

main() {
  local cmd="${1:-}"
  [[ -n "$cmd" ]] || usage
  shift
  init
  case "$cmd" in
    add)        cmd_add "$@" ;;
    del|remove) cmd_del "$@" ;;
    list)       cmd_list ;;
    link)       cmd_link "$@" ;;
    sync)       cmd_sync ;;
    *)          usage ;;
  esac
}

main "$@"

