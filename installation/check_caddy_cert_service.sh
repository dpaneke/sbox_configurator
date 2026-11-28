sudo touch /etc/systemd/system/check-caddy-cert.service
cat > /etc/systemd/system/check-caddy-cert.service << 'EOF'
[Unit]
Description=Check Caddy TLS certificate for sing-box
After=caddy.service

[Service]
Type=oneshot
ExecStart=/root/sbox_configurator/check-caddy-cert.sh
EOF
sudo touch /etc/systemd/system/check-caddy-cert.timer
cat > /etc/systemd/system/check-caddy-cert.timer << 'EOF'
[Unit]
Description=Periodically check Caddy certificate

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
Persistent=true

[Install]
WantedBy=timers.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now check-caddy-cert.timer