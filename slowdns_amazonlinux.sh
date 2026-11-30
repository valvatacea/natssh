#!/bin/bash
# Installer SlowDNS (SSH over DNS) untuk natssh — Amazon Linux.
# Dipanggil dari natssh_amazonlinux.sh atau dijalankan manual dari folder natssh.
# Paket binary diambil dari packages/slowdns-linux-amd64.tar.gz (repo natssh).

set -u

RED='\u001b[0;31m'
GREEN='\u001b[0;32m'
YELLOW='\u001b[0;33m'
NC='\u001b[0m'

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${DIR}/config/.env"
PKG="${DIR}/packages/slowdns-linux-amd64.tar.gz"
INSTALL_DIR="${DIR}/slowdns"
UNIT="/etc/systemd/system/slowdns.service"

env_set() {
    local key="$1" val="$2"
    mkdir -p "$(dirname "$ENV_FILE")"
    if grep -q "^${key}=" "$ENV_FILE" 2>/dev/null; then
        sed -i "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"
    else
        echo "${key}=${val}" >> "$ENV_FILE"
    fi
}

muat_env() {
    [ -f "$ENV_FILE" ] || return 0
    set -a
    . "$ENV_FILE"
    set +a
}

if [ "${EUID}" -ne 0 ]; then
    echo -e "${RED}Jalankan sebagai root.${NC}"
    exit 1
fi

[ -f "$PKG" ] || { echo -e "${RED}Paket tidak ditemukan: $PKG${NC}"; exit 1; }
command -v systemctl >/dev/null || { echo -e "${RED}systemd tidak tersedia.${NC}"; exit 1; }
for cmd in ss ip install tar; do
    command -v "$cmd" >/dev/null || { echo -e "${RED}Perintah wajib tidak ada: $cmd${NC}"; exit 1; }
done

muat_env

if [ -f "$UNIT" ] || [ -n "${SLOWDNS_NS:-}" ] || [ -n "${SLOWDNS_PUBKEY:-}" ]; then
    echo -e "${YELLOW}Peringatan: SlowDNS sudah terkonfigurasi.${NC}"
    read -p "Lanjutkan reinstall? Config dan keypair akan dipakai ulang. (y/N): " konfirmasi
    [[ "$konfirmasi" =~ ^[Yy]$ ]] || { echo -e "${RED}Dibatalkan.${NC}"; exit 0; }
fi

ENV_BACKUP=0
if [ -f "$ENV_FILE" ]; then
    cp "$ENV_FILE" "${ENV_FILE}.slowdns.bak"
    ENV_BACKUP=1
fi
_rollback() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$ENV_BACKUP" -eq 1 ] && [ -f "${ENV_FILE}.slowdns.bak" ]; then
        cp "${ENV_FILE}.slowdns.bak" "$ENV_FILE"
        echo -e "${RED}Rollback: .env dikembalikan dari backup.${NC}"
    fi
}
trap _rollback EXIT

# Semua variabel dipertahankan; tidak ada yang dihapus.
domain="${SLOWDNS_HOST:-${DOMAIN:-}}"
domain="$(echo "$domain" | xargs)"
[ -n "$domain" ] || { echo -e "${RED}SLOWDNS_HOST / DOMAIN wajib diisi.${NC}"; exit 1; }

ns="${SLOWDNS_NS:-}"
read -p "SlowDNS NS (kosong = pakai nilai di .env): " ns_input
ns_input="$(echo "$ns_input" | xargs)"
[ -n "$ns_input" ] && ns="$ns_input"
[ -n "$ns" ] || { echo -e "${RED}NS wajib diisi.${NC}"; exit 1; }
[[ "$ns" =~ ^[a-zA-Z0-9.-]{3,100}$ ]] || { echo -e "${RED}Format NS salah.${NC}"; exit 1; }

if [ "${SLOWDNS_DISPATCH_ENABLED:-0}" = "1" ]; then
    upstream="${SLOWDNS_UPSTREAM:-${SLOWDNS_DISPATCH_LISTEN:-127.0.0.1:20022}}"
    echo -e "${YELLOW}Dispatcher aktif — upstream dikunci ke ${upstream} (tidak ditanya/ diubah).${NC}"
else
    upstream="${SLOWDNS_UPSTREAM:-127.0.0.1:22}"
    read -p "Upstream SSH [$upstream]: " upstream_input
    upstream_input="$(echo "$upstream_input" | xargs)"
    [ -n "$upstream_input" ] && upstream="$upstream_input"
fi

record_type="${SLOWDNS_RECORD_TYPE:-auto}"

# Hindari auto :53 karena systemd-resolved memakai 127.0.0.53/54.
listen_ip="${SLOWDNS_LISTEN_IP:-}"
if [ -z "$listen_ip" ]; then
    listen_ip="$(ip -o -4 addr show scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}')"
fi
read -p "Listener IP UDP 53 [$listen_ip]: " listen_input
listen_input="$(echo "$listen_input" | xargs)"
[ -n "$listen_input" ] && listen_ip="$listen_input"
[ -n "$listen_ip" ] || { echo -e "${RED}Listener IP wajib diisi.${NC}"; exit 1; }

echo -e "\n[*] Menyiapkan folder $INSTALL_DIR ..."
mkdir -p "$INSTALL_DIR"
tar -xzf "$PKG" -C "$INSTALL_DIR"
chmod 0755 "$INSTALL_DIR/slowdns" "$INSTALL_DIR/install.sh"

# Pakai key lama kalau ada; kalau tidak, installer paket yang generate.
if [ -f "${DIR}/dnstt/server.key" ] && [ ! -f "$INSTALL_DIR/server.key" ]; then
    cp "${DIR}/dnstt/server.key" "$INSTALL_DIR/server.key"
    [ ! -f "${DIR}/dnstt/server.pub" ] || cp "${DIR}/dnstt/server.pub" "$INSTALL_DIR/server.pub"
    echo -e "${YELLOW}Mencoba memakai keypair DNSTT lama.${NC}"
fi

echo -e "[*] Menjalankan installer paket SlowDNS (listen ${listen_ip}:53, NS ${ns}) ..."
printf '%s\n%s\n%s\n%s\n' "$listen_ip" "53" "$ns" "$upstream" | bash "$INSTALL_DIR/install.sh"

[ -s "$INSTALL_DIR/server.pub" ] || { echo -e "${RED}server.pub tidak dibuat.${NC}"; exit 1; }
pubkey="$(tr -d '[:space:]' < "$INSTALL_DIR/server.pub")"

env_set "SLOWDNS_HOST" "$domain"
env_set "SLOWDNS_NS" "$ns"
env_set "SLOWDNS_UPSTREAM" "$upstream"
env_set "SLOWDNS_RECORD_TYPE" "$record_type"
env_set "SLOWDNS_LISTEN_IP" "$listen_ip"
env_set "SLOWDNS_PUBKEY" "$pubkey"

# Dispatcher SSH + Xray — unit dipasang tapi TIDAK di-start / di-enable di sini.
DISPATCH_SCRIPT="${DIR}/slowdns_dispatch.py"
DISPATCH_UNIT="/etc/systemd/system/slowdns-dispatch.service"
PYTHON_BIN="$(command -v python3 || true)"
if [ -f "$DISPATCH_SCRIPT" ] && [ -n "$PYTHON_BIN" ]; then
    chmod 0755 "$DISPATCH_SCRIPT"
    cat > "$DISPATCH_UNIT" <<EOF
[Unit]
Description=SlowDNS dispatcher (SSH + Xray)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${DIR}
ExecStart=${PYTHON_BIN} ${DISPATCH_SCRIPT}
Restart=on-failure
RestartSec=2
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    echo -e "${YELLOW}Dispatcher: unit terpasang, belum di-start. Aktifkan lewat menu setelah konfirmasi.${NC}"
else
    echo -e "${YELLOW}Dispatcher: script/python3 tidak ada, unit tidak dibuat.${NC}"
fi

if ! grep -q '^SLOWDNS_EXTRA_ARGS=' "$INSTALL_DIR/slowdns.env" 2>/dev/null; then
    echo "SLOWDNS_EXTRA_ARGS=\"-record-type ${record_type}\"" >> "$INSTALL_DIR/slowdns.env"
fi

# Router SNI Xray — dilepas dari nama DNSTT, tapi tidak menyentuh SSH Direct inline di stream.conf.
mkdir -p /etc/nginx/stream.d
read -p "VMess SNI domain (kosong skip): " vmess_domain
read -p "VMess port [10001]: " vmess_port
vmess_port=${vmess_port:-10001}
read -p "VLESS SNI domain (kosong skip): " vless_domain
read -p "VLESS port [10002]: " vless_port
vless_port=${vless_port:-10002}
read -p "Trojan SNI domain (kosong skip): " trojan_domain
read -p "Trojan port [10003]: " trojan_port
trojan_port=${trojan_port:-10003}

{
    echo "map \$ssl_preread_server_name \$sni_backend {"
    [ -n "$vmess_domain" ] && echo "    ${vmess_domain}   127.0.0.1:${vmess_port};"
    [ -n "$vless_domain" ] && echo "    ${vless_domain}   127.0.0.1:${vless_port};"
    [ -n "$trojan_domain" ] && echo "    ${trojan_domain}  127.0.0.1:${trojan_port};"
    echo "    default            127.0.0.1:22;"
    echo "}"
    echo ""
    echo "server {"
    echo "    listen 127.0.0.1:9000;"
    echo "    proxy_pass \$sni_backend;"
    echo "    ssl_preread on;"
    echo "}"
} > /etc/nginx/stream.d/sni.conf

if nginx -t >/dev/null 2>&1; then
    read -p "Restart nginx sekarang? (y/N): " restart_nginx
    if [[ "$restart_nginx" =~ ^[Yy]$ ]]; then
        systemctl restart nginx >/dev/null 2>&1 || true
        echo -e "${GREEN}Nginx direstart.${NC}"
    else
        echo -e "${YELLOW}Nginx belum direstart. Lakukan manual setelah siap.${NC}"
    fi
else
    rm -f /etc/nginx/stream.d/sni.conf
    echo -e "${RED}Config nginx invalid; sni.conf dihapus.${NC}"
fi

if [ "$ENV_BACKUP" -eq 1 ]; then
    rm -f "${ENV_FILE}.slowdns.bak"
fi
trap - EXIT

echo -e "\n${GREEN}SlowDNS siap.${NC}"
echo -e "Service : ${YELLOW}systemctl status slowdns${NC}"
echo -e "NS      : ${GREEN}${ns}${NC}"
echo -e "PubKey  : ${GREEN}${pubkey}${NC}"
echo -e "${YELLOW}Pastikan DNS dan UDP 53 publik sudah diarahkan ke VPS oleh kamu.${NC}"
