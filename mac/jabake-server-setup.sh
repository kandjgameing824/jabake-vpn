#!/usr/bin/env bash
# ---------------------------------------------------------------------------
#  Jabake VPN — server setup
#  Run as root on a fresh Ubuntu 22.04/24.04 or Debian 12 server.
#
#  What it builds:
#    Xray-core with VLESS + REALITY + XTLS-Vision on TCP port 443.
#    To a network filter, the connection looks like ordinary HTTPS to a real
#    website (www.microsoft.com by default), and the server answers probes
#    exactly like that website would.
#
#  Re-running is safe: keys are kept, so existing devices keep working.
#  Optional: JABAKE_SNI=some.other.site bash jabake-server-setup.sh
# ---------------------------------------------------------------------------
set -euo pipefail

PORT=443
PORT2=8443
STATE_DIR="${JABAKE_STATE_DIR:-/usr/local/etc/xray}"
STATE="$STATE_DIR/jabake.env"
CONF="$STATE_DIR/config.json"
XRAY="${JABAKE_XRAY:-/usr/local/bin/xray}"

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf '\nJABAKE_ERROR=%s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Please run this as root."
command -v apt-get >/dev/null 2>&1 || die "This server isn't Ubuntu/Debian. Recreate it with Ubuntu 24.04."

# --- packages ---------------------------------------------------------------
if [ -z "${JABAKE_TEST:-}" ]; then
  say "Updating packages (this is the slow part)"
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
  apt-get -o DPkg::Lock::Timeout=600 update -y -qq
  apt-get -o DPkg::Lock::Timeout=600 install -y -qq curl unzip openssl ca-certificates iproute2 fail2ban >/dev/null
  systemctl enable --now fail2ban >/dev/null 2>&1 || true

  say "Installing Xray"
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install >/dev/null 2>&1 \
    || die "Couldn't install Xray (GitHub download failed). Try running the setup again."
  [ -x "$XRAY" ] || die "Xray install finished but the program is missing."
fi

# --- make sure nothing else owns port 443 -----------------------------------
if [ -z "${JABAKE_TEST:-}" ]; then
  systemctl stop xray >/dev/null 2>&1 || true
  for pt in $PORT $PORT2; do
    if ss -ltnH "sport = :$pt" 2>/dev/null | grep -q .; then
      die "Something else on the server is already using port $pt (like a web server). Use a fresh server."
    fi
  done
fi

# --- keys (generated once, then reused) -------------------------------------
mkdir -p "$STATE_DIR"
if [ -f "$STATE" ]; then
  say "Reusing existing Jabake keys"
  # shellcheck disable=SC1090
  . "$STATE"
else
  say "Generating keys"
  UUID=$("$XRAY" uuid)
  KEYS=$("$XRAY" x25519)
  # Xray prints either "Private key:/Public key:" (older) or
  # "PrivateKey:/Password (PublicKey):" (newer). Last field works for both.
  PRIV=$(printf '%s\n' "$KEYS" | awk '/^Private/ {print $NF; exit}')
  PUB=$(printf '%s\n' "$KEYS"  | awk '/Public/   {print $NF; exit}')
  SID=$(openssl rand -hex 8)
  SNI="${JABAKE_SNI:-www.microsoft.com}"
  umask 077
  printf 'UUID=%s\nPRIV=%s\nPUB=%s\nSID=%s\nSNI=%s\n' "$UUID" "$PRIV" "$PUB" "$SID" "$SNI" > "$STATE"
  umask 022
fi
# backup route settings (added in v2; also upgrades older servers)
if [ -z "${SVC:-}" ] || [ -z "${SNI2:-}" ]; then
  SVC=$(openssl rand -hex 6); SNI2="${JABAKE_SNI2:-dl.google.com}"
  printf 'SVC=%s\nSNI2=%s\n' "$SVC" "$SNI2" >> "$STATE"
fi
for v in UUID PRIV PUB SID SNI SVC SNI2; do
  [ -n "${!v:-}" ] || die "Key generation failed ($v is empty)."
done

# --- check the cover website speaks TLS 1.3 (REALITY needs it) --------------
if [ -z "${JABAKE_TEST:-}" ]; then
  if ! timeout 8 openssl s_client -connect "$SNI:443" -servername "$SNI" -tls1_3 </dev/null >/dev/null 2>&1; then
    printf 'Warning: %s did not answer with TLS 1.3 from this server. The VPN may not connect.\n' "$SNI" >&2
  fi
fi

# --- Xray config ------------------------------------------------------------
say "Writing config"
cat > "$CONF" <<JSON
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "jabake-in",
      "listen": "0.0.0.0",
      "port": $PORT,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$UUID", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "raw",
        "security": "reality",
        "realitySettings": {
          "target": "$SNI:443",
          "serverNames": [ "$SNI" ],
          "privateKey": "$PRIV",
          "shortIds": [ "$SID" ]
        }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true }
    },
    {
      "tag": "jabake-backup",
      "listen": "0.0.0.0",
      "port": $PORT2,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$UUID" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "grpc",
        "grpcSettings": { "serviceName": "$SVC" },
        "security": "reality",
        "realitySettings": {
          "target": "$SNI2:443",
          "serverNames": [ "$SNI2" ],
          "privateKey": "$PRIV",
          "shortIds": [ "$SID" ]
        }
      },
      "sniffing": { "enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true }
    }
  ],
  "outbounds": [
    { "tag": "direct", "protocol": "freedom" },
    { "tag": "block",  "protocol": "blackhole" }
  ],
  "routing": {
    "rules": [
      { "type": "field", "ip": ["geoip:private"], "outboundTag": "block" },
      { "type": "field", "protocol": ["bittorrent"], "outboundTag": "block" }
    ]
  }
}
JSON
chmod 644 "$CONF"

if [ -z "${JABAKE_TEST:-}" ]; then
  "$XRAY" run -test -config "$CONF" >/dev/null || die "Xray rejected the config."

  # --- speed: BBR congestion control ---------------------------------------
  say "Tuning network for speed (BBR)"
  printf 'net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\n' > /etc/sysctl.d/99-jabake.conf
  sysctl --system >/dev/null 2>&1 || true

  # --- firewall -------------------------------------------------------------
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "$PORT/tcp" >/dev/null
    ufw allow "$PORT2/tcp" >/dev/null
  fi

  # --- start ----------------------------------------------------------------
  say "Starting Jabake VPN service"
  systemctl enable xray >/dev/null 2>&1
  systemctl restart xray
  sleep 2
  systemctl is-active --quiet xray || die "Xray didn't start. Check: journalctl -u xray -n 30"
fi

# --- connection key ---------------------------------------------------------
IP="${JABAKE_IP:-}"
[ -n "$IP" ] || IP=$(curl -4 -fsS --max-time 6 https://api.ipify.org 2>/dev/null || true)
[ -n "$IP" ] || IP=$(curl -4 -fsS --max-time 6 https://ifconfig.me 2>/dev/null || true)
[ -n "$IP" ] || IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[ -n "$IP" ] || die "Couldn't detect this server's public IP."

KEY="vless://$UUID@$IP:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp#Jabake%20VPN"
KEY2="vless://$UUID@$IP:$PORT2?encryption=none&security=reality&sni=$SNI2&fp=chrome&pbk=$PUB&sid=$SID&type=grpc&serviceName=$SVC#Jabake%20Backup"

say "Done! Jabake VPN server is running on $IP (TCP $PORT main, TCP $PORT2 backup)"
printf '\nYour Jabake key (keep it private — anyone with it can use your server):\n\n'
printf 'JABAKE_KEY=%s\n' "$KEY"
printf 'JABAKE_KEY2=%s\n\n' "$KEY2"
