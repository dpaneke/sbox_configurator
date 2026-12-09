
#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================
# CONFIGURATION
# ============================================================

CLIENT_IP="172.29.172.2"
ROUTING_TABLE="200"
TPROXY_PORT="12345"

INTERFACE="amn0"
FW_MARK="0x200"
RULE_PRIORITY="100"

SERVER_IP="185.106.97.232"
AWG_UDP_PORT="49580"

NFT_TABLE="amnezia_tproxy"
UFW_BEFORE_RULES="/etc/ufw/before.rules"

SERVICE_NAME="amnezia-tproxy"
CONFIG_DIR="/etc/amnezia-tproxy"
NFT_CONFIG="${CONFIG_DIR}/rules.nft"
INIT_SCRIPT="/usr/local/sbin/amnezia-tproxy-init"

WATCHDOG_SCRIPT="/usr/local/sbin/amnezia-tproxy-watchdog"
WATCHDOG_SERVICE="amnezia-tproxy-watchdog"
WATCHDOG_TIMER="amnezia-tproxy-watchdog"

# ============================================================
# HELPERS
# ============================================================

log() {
    echo "[INFO] $*"
}

die() {
    echo "[ERROR] $*" >&2
    exit 1
}

[[ $EUID -eq 0 ]] || die "Run as root"

for cmd in nft ip iptables ufw awk grep; do
    command -v "$cmd" >/dev/null 2>&1 ||
        die "Required command not found: $cmd"
done

[[ -f "$UFW_BEFORE_RULES" ]] ||
    die "UFW before.rules not found"

ip link show "$INTERFACE" >/dev/null 2>&1 ||
    die "Interface $INTERFACE does not exist"

# Check that the selected routing priority is reserved
EXISTING_RULE=$(ip rule show | awk -v p="${RULE_PRIORITY}:" '$1 == p')

if [[ -n "$EXISTING_RULE" ]] &&
   ! grep -q "fwmark ${FW_MARK}.*lookup ${ROUTING_TABLE}" \
       <<< "$EXISTING_RULE"; then
    die "Routing priority ${RULE_PRIORITY} is already occupied: ${EXISTING_RULE}"
fi

# ============================================================
# 1. CREATE NFTABLES CONFIGURATION
# ============================================================

log "Creating nftables configuration..."

mkdir -p "$CONFIG_DIR"

cat > "$NFT_CONFIG" <<EOF
table inet ${NFT_TABLE} {
    chain prerouting {
        type filter hook prerouting priority mangle; policy accept;

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            tcp dport 53 counter return

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            udp dport 53 counter return

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            udp sport ${AWG_UDP_PORT} counter return

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            ip daddr {
                10.0.0.0/8,
                127.0.0.0/8,
                169.254.0.0/16,
                172.16.0.0/12,
                ${SERVER_IP},
                192.168.0.0/16
            } counter return

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            meta l4proto tcp \
            counter tproxy ip to :${TPROXY_PORT} \
            meta mark set ${FW_MARK} accept

        iifname "${INTERFACE}" ip saddr ${CLIENT_IP} \
            meta l4proto udp \
            counter tproxy ip to :${TPROXY_PORT} \
            meta mark set ${FW_MARK} accept
    }
}
EOF

# Validate nftables syntax before applying
nft -c -f "$NFT_CONFIG" ||
    die "Invalid nftables configuration"

# ============================================================
# 2. CREATE POLICY ROUTING INIT SCRIPT
# ============================================================

log "Creating policy routing init script..."

cat > "$INIT_SCRIPT" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail

INTERFACE="${INTERFACE}"
ROUTING_TABLE="${ROUTING_TABLE}"
FW_MARK="${FW_MARK}"
RULE_PRIORITY="${RULE_PRIORITY}"
NFT_TABLE="${NFT_TABLE}"
NFT_CONFIG="${NFT_CONFIG}"

# Wait for AmneziaWG interface
for i in {1..300}; do
    if ip link show "\$INTERFACE" >/dev/null 2>&1; then
        break
    fi

    if [[ \$i -eq 300 ]]; then
        echo "Interface \$INTERFACE did not appear"
        exit 1
    fi

    sleep 1
done

# Apply nftables rules
nft delete table inet "\$NFT_TABLE" 2>/dev/null || true
nft -f "\$NFT_CONFIG"

# Configure policy routing
ip rule del pref "\$RULE_PRIORITY" 2>/dev/null || true

ip rule add pref "\$RULE_PRIORITY" \
    fwmark "\${FW_MARK}/0xffffffff" \
    lookup "\$ROUTING_TABLE"

ip route replace local 0.0.0.0/0 \
    dev lo table "\$ROUTING_TABLE"

echo "TPROXY nftables and policy routing configured"
EOF

chmod 0755 "$INIT_SCRIPT"

# ============================================================
# 3. CONFIGURE UFW
# ============================================================

log "Configuring UFW..."

UFW_RULE="-A ufw-not-local -i ${INTERFACE} -s ${CLIENT_IP} -m mark --mark ${FW_MARK}/0xffffffff -j ACCEPT"

if ! grep -Fxq -- "$UFW_RULE" "$UFW_BEFORE_RULES"; then

    # Backup original configuration
    cp -a "$UFW_BEFORE_RULES" \
        "${UFW_BEFORE_RULES}.backup.$(date +%Y%m%d_%H%M%S)"

    TMP_FILE=$(mktemp)

    # Insert exactly once, before the first rule in ufw-not-local
    awk -v rule="$UFW_RULE" '
        /^-A ufw-not-local / && !inserted {
            print rule
            inserted=1
        }
        { print }
        END {
            if (!inserted) exit 42
        }
    ' "$UFW_BEFORE_RULES" > "$TMP_FILE" ||
        die "Cannot find ufw-not-local rules in before.rules"

    cat "$TMP_FILE" > "$UFW_BEFORE_RULES"
    rm -f "$TMP_FILE"

else
    log "UFW rule already exists"
fi

# ============================================================
# 4. CREATE SYSTEMD SERVICE
# ============================================================

log "Creating systemd service..."

cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=AmneziaWG sing-box TPROXY routing
Wants=network-online.target docker.service sing-box.service
After=network-online.target docker.service ufw.service
Before=sing-box.service

[Service]
TimeoutStartSec=360
Type=oneshot
ExecStart=${INIT_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload

# ============================================================
# 5. CREATE WATCHDOG SCRIPT AND SYSTEMD UNITS
# ============================================================

log "Creating TPROXY watchdog..."

cat > "$WATCHDOG_SCRIPT" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail

TAG="amnezia-tproxy-watchdog"

RULE_PRIORITY="${RULE_PRIORITY}"
FW_MARK="${FW_MARK}"
ROUTING_TABLE="${ROUTING_TABLE}"

log() {
    echo "[\$(date '+%F %T')] [\$TAG] \$*"
}

# ------------------------------------------------------------
# Check and restore policy routing rule
# ------------------------------------------------------------

RULES=\$(ip -4 rule show pref "\$RULE_PRIORITY")

if ! grep -qF \
    "fwmark \${FW_MARK}/0xffffffff lookup \${ROUTING_TABLE}" \
    <<< "\$RULES"; then

    if [[ -n "\$RULES" ]]; then
        log "ERROR: priority \$RULE_PRIORITY is occupied: \$RULES"
    else
        if ip -4 rule add pref "\$RULE_PRIORITY" \
            fwmark "\${FW_MARK}/0xffffffff" \
            lookup "\$ROUTING_TABLE"; then

            log "Restored policy routing rule"
        else
            log "ERROR: failed to restore policy routing rule"
        fi
    fi
fi

# ------------------------------------------------------------
# Check and restore routing table
# ------------------------------------------------------------

ROUTES=\$(ip -4 route show table "\$ROUTING_TABLE")

if ! grep -qE '^local default dev lo([[:space:]]|$)' \
    <<< "\$ROUTES"; then

    if ip -4 route replace local 0.0.0.0/0 \
        dev lo table "\$ROUTING_TABLE"; then

        log "Restored local route in table \$ROUTING_TABLE"
    else
        log "ERROR: failed to restore route"
    fi
fi
EOF

chmod 0755 "$WATCHDOG_SCRIPT"

cat > "/etc/systemd/system/${WATCHDOG_SERVICE}.service" <<EOF
[Unit]
Description=AmneziaWG TPROXY routing watchdog
Requires=${SERVICE_NAME}.service
After=${SERVICE_NAME}.service

[Service]
Type=oneshot
ExecStart=${WATCHDOG_SCRIPT}
EOF

cat > "/etc/systemd/system/${WATCHDOG_TIMER}.timer" <<EOF
[Unit]
Description=AmneziaWG TPROXY routing watchdog timer

[Timer]
OnBootSec=30s
OnUnitActiveSec=30s
AccuracySec=1s
Unit=${WATCHDOG_SERVICE}.service

[Install]
WantedBy=timers.target
EOF

log "Watchdog script and systemd units created"

# ============================================================
# 6. RELOAD UFW
# ============================================================

log "Reloading UFW..."

ufw reload

# ============================================================
# 7. ENABLE AND START SERVICE
# ============================================================

log "Enabling systemd service..."

systemctl enable "${SERVICE_NAME}.service"

log "Starting TPROXY initialization..."

systemctl restart "${SERVICE_NAME}.service"

# Enable and start watchdog timer

log "Enabling TPROXY watchdog..."

systemctl daemon-reload

systemctl enable --now "${WATCHDOG_TIMER}.timer"

log "Watchdog timer enabled"

# ============================================================
# 8. VERIFICATION
# ============================================================

log "Checking watchdog..."

systemctl status "${WATCHDOG_TIMER}.timer" --no-pager

systemctl list-timers "${WATCHDOG_TIMER}.timer" --no-pager

systemctl start "${WATCHDOG_SERVICE}.service"

journalctl -u "${WATCHDOG_SERVICE}.service" -n 10 --no-pager

log "Checking nftables..."

nft list table inet "$NFT_TABLE" ||
    die "nftables table not found"

log "Checking policy routing..."

ip rule show
ip route show table "$ROUTING_TABLE"

log "Checking UFW..."

iptables -t filter -C ufw-not-local \
    -i "$INTERFACE" \
    -s "$CLIENT_IP" \
    -m mark --mark "${FW_MARK}/0xffffffff" \
    -j ACCEPT ||
    die "UFW exception was not installed"

log "Checking systemd..."

systemctl status "${SERVICE_NAME}.service" --no-pager

echo
log "Installation completed successfully!"
# Для удаления правила - nft delete table inet amnezia_tproxy